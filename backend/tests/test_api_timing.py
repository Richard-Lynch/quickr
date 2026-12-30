"""``getTopicTiming`` over HTTP (docs/specs/timers.md §9.2).

Each timing-stats vector is seeded as a topic (its versions, with each version's steps) and
entries with the vector's ``timing``; the endpoint must answer the vector's ``expected``.
"""

from __future__ import annotations

import copy
import dataclasses
import json
from typing import Any
from uuid import UUID

import httpx
import pytest
from sqlalchemy import func, null, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Channel, Entry, Topic, TopicVersion
from app.services import run_fold, timing_stats
from tests.helpers import make_topic, record
from tests.spec_cases import timing_stats_v3_cases
from tests.test_timing_stats_vectors import stats_json, to_entry, to_timer
from tests.vectors import FIXTURES_DIR

_FILE = json.loads((FIXTURES_DIR / "timing-stats-vectors.json").read_text())
VECTORS = _FILE["cases"]
# Stats v4 (run-epic.md §1.4, §1.6, §1.7): bad data, cycles and targets.
CASES = {c["name"]: c for c in [*VECTORS, *_FILE["cases_v4"]]}
SLUG = "routine"


async def seed(
    db: AsyncSession,
    case: dict[str, Any],
    versions_of: dict[int, int] | None = None,
    origins: dict[int, tuple[str, Channel]] | None = None,
) -> None:
    """The case's topic and entries; entry ``i`` (0-based) is recorded against version
    ``versions_of[i]``, by default its own ``version`` or the current one, with its ``excluded``
    flag and with source and channel ``origins[i]``,
    by default ``("test", api)``. An untimed entry's timing is SQL NULL, as the server stores it."""
    topic = Topic(slug=SLUG, name="Routine", current_version=case["current_version"])
    db.add(topic)
    rows: dict[int, TopicVersion] = {}
    for number, timer in case["versions"].items():
        rows[int(number)] = TopicVersion(
            topic=topic,
            version=int(number),
            questions=[],
            timer=timer,  # the normalised Timer v2, lap types included
        )
        db.add(rows[int(number)])
    await db.flush()
    for i, e in enumerate(case["entries"]):
        version = rows[(versions_of or {}).get(i, e.get("version", case["current_version"]))]
        source, channel = (origins or {}).get(i, ("test", Channel.api))
        db.add(
            Entry(
                id=UUID(e["entry_id"]),
                topic_id=topic.id,
                topic_version_id=version.id,
                version=version.version,
                source=source,
                channel=channel,
                captured_at=run_fold.from_ms(run_fold.parse_instant(e["captured_at"])),
                timing=null() if e["timing"] is None else e["timing"],
                excluded=e.get("excluded", False),
            )
        )
    await db.commit()


async def timing(client: httpx.AsyncClient, ref: str = SLUG, **params: Any) -> dict[str, Any]:
    r = await client.get(f"/topics/{ref}/timing", params=params)
    assert r.status_code == 200, r.text
    body: dict[str, Any] = r.json()
    return body


def expected(
    case: dict[str, Any], indices: list[int], versions_of: dict[int, int] | None = None
) -> dict[str, Any]:
    """The reference stats over a subset of the case's entries, with every version; entry ``i``
    is of version ``versions_of[i]`` when the seed recorded it on that one (its cycles are
    counted under its own version's lap types)."""
    versions = {int(n): to_timer(t) for n, t in case["versions"].items()}
    entries = [
        dataclasses.replace(to_entry(case["entries"][i]), version=(versions_of or {}).get(i)) for i in indices
    ]
    return stats_json(timing_stats.timing_stats(entries, versions, case["current_version"]))


@pytest.mark.parametrize("name", list(CASES))
async def test_endpoint_matches_the_vectors(name: str, db: AsyncSession, client: httpx.AsyncClient) -> None:
    await seed(db, CASES[name])
    assert await timing(client) == CASES[name]["expected"]


@pytest.mark.parametrize("name", timing_stats_v3_cases())
async def test_lap_types_are_served(name: str, db: AsyncSession, client: httpx.AsyncClient) -> None:
    """T31 (timers2.md §7.4): every v3 case through the endpoint carries the vector's
    ``lap_types``, top level and per series point."""
    case = CASES[name]
    assert case["expected"]["lap_types"]  # the case does carry lap types
    await seed(db, case)
    body = await timing(client)
    assert body == case["expected"]
    assert [p["lap_types"] for p in body["series"]] == [p["lap_types"] for p in case["expected"]["series"]]


async def test_an_untyped_topic_answers_no_lap_types(db: AsyncSession, client: httpx.AsyncClient) -> None:
    """Untyped laps count only toward ``laps``: ``lap_types`` is empty and so is each point's."""
    case = CASES["laps"]
    assert all(not t or not t.get("laps") for t in case["versions"].values())
    await seed(db, case)
    body = await timing(client)
    assert body["laps"]["runs_with_laps"] > 0
    assert body["lap_types"] == []
    assert {json.dumps(p["lap_types"]) for p in body["series"]} == {"{}"}


async def test_lap_types_follow_the_version_filter(db: AsyncSession, client: httpx.AsyncClient) -> None:
    """A renamed lap type keeps the latest version's label whatever the filter (§7.4)."""
    case = CASES["lap_types_renamed_across_versions"]
    versions = sorted(int(n) for n in case["versions"])
    of = {i: versions[min(i, len(versions) - 1)] for i in range(len(case["entries"]))}
    await seed(db, case, versions_of=of)
    for number in versions:
        indices = [i for i, v in of.items() if v == number]
        assert await timing(client, version=number) == expected(case, indices, of)


async def test_untimed_entries_are_sql_null(db: AsyncSession, client: httpx.AsyncClient) -> None:
    """The seed stores no JSON 'null', so the endpoint's SQL filter is what drops them."""
    case = CASES["untimed-entries-ignored"]
    await seed(db, case)
    untimed = sum(e["timing"] is None for e in case["entries"])
    assert untimed > 0
    assert (await db.execute(select(func.count()).where(Entry.timing.is_(None)))).scalar_one() == untimed
    assert await timing(client) == case["expected"]


async def test_source_and_channel_filter(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["odd-median"]
    await seed(db, case, origins={0: ("watch", Channel.ios), 1: ("phone", Channel.ui)})
    assert await timing(client, source="watch") == expected(case, [0])
    assert await timing(client, source="phone") == expected(case, [1])
    assert await timing(client, channel="ios") == expected(case, [0])
    assert await timing(client, channel="ui") == expected(case, [1])
    assert await timing(client, channel="api") == expected(case, [2])
    assert await timing(client, source="watch", channel="ui") == expected(case, [])


async def test_from_and_to_filter_on_captured_at(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["skipped-steps"]
    await seed(db, case)
    at = [e["captured_at"] for e in case["entries"]]
    # captured_from is inclusive, captured_to exclusive: entries 1 and 2 of 0 to 3.
    body = await timing(client, captured_from=at[1], captured_to=at[3])
    assert body == expected(case, [1, 2])
    assert [p["entry_id"] for p in body["series"]] == [case["entries"][i]["entry_id"] for i in (1, 2)]
    assert await timing(client, captured_from=at[3]) == expected(case, [3])


async def test_version_filter_keeps_the_latest_labels(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["renamed-and-removed-steps"]
    of = {0: 1, 1: 2, 2: 3, 3: 3}
    await seed(db, case, versions_of=of)
    body = await timing(client, version=1)
    assert body == expected(case, [0], of)
    assert [(s["key"], s["label"], s["current"]) for s in body["steps"]] == [
        ("shower", "Wash", True),
        ("brekkie", "Breakfast", True),
        ("teeth", "Teeth", False),
    ]


async def test_a_removed_step_keeps_its_last_versions_label(
    db: AsyncSession, client: httpx.AsyncClient
) -> None:
    """Labels come from every version, not only the current one or those in range: 'teeth' is
    renamed in v2 and removed in v3, and its only run was on v1."""
    case = copy.deepcopy(CASES["renamed-and-removed-steps"])
    case["versions"]["2"]["steps"].append({"key": "teeth", "label": "Brush teeth"})
    of = {0: 1, 1: 2, 2: 3, 3: 3}
    await seed(db, case, versions_of=of)
    body = await timing(client)
    assert body == expected(case, [0, 1, 2, 3], of)
    assert {s["key"]: s["label"] for s in body["steps"]}["teeth"] == "Brush teeth"
    assert await timing(client, version=1) == expected(case, [0], of)


async def test_untimed_topic_answers_zero_counts(client: httpx.AsyncClient) -> None:
    await make_topic(client)
    await record(client, "sleep-log", {"hours": 7, "wakeups": 0, "quality": "ok"})
    assert await timing(client, "sleep-log") == CASES["empty"]["expected"]


async def test_unknown_topic_is_not_found(client: httpx.AsyncClient) -> None:
    r = await client.get("/topics/nope/timing")
    assert r.status_code == 404
    assert r.json()["code"] == "not_found"


# --- run-epic.md §1.4, §1.6, §1.7 (stats v4) ------------------------------------------------


async def test_excluded_entry_counts_but_feeds_no_summary(
    db: AsyncSession, client: httpx.AsyncClient
) -> None:
    case = CASES["excluded_entry"]
    await seed(db, case)
    body = await timing(client)
    assert body == case["expected"]
    assert (body["runs"], body["excluded_runs"], body["complete_runs"]) == (3, 1, 2)
    assert body["total"] == {"best_ms": 80_000, "median_ms": 95_000, "mean_ms": 95_000}
    assert [p["excluded"] for p in body["series"]] == [False, True, False]
    assert body["paused"]["runs_with_pauses"] == 0  # the excluded run's pause feeds nothing
    # The filter narrows the range like any other: bad data only, or none of it.
    only = await timing(client, excluded="true")
    assert (only["runs"], only["excluded_runs"], only["total"]["best_ms"]) == (1, 1, None)
    without = await timing(client, excluded="false")
    assert (without["runs"], without["excluded_runs"], without["total"]) == (2, 0, body["total"])


async def test_excluded_lap_left_out_of_type(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["excluded_lap"]
    await seed(db, case)
    body = await timing(client)
    assert body == case["expected"]
    run_type = body["lap_types"][0]
    assert (run_type["key"], run_type["laps"], run_type["best_ms"], run_type["mean_ms"]) == (
        "run",
        2,
        50_000,
        55_000,
    )
    assert body["series"][0]["lap_types"] == {"run": 60_000, "rest": 45_000}


async def test_counted_ms(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["counted_ms"]
    await seed(db, case)
    body = await timing(client)
    assert body == case["expected"]
    assert [(p["active_ms"], p["counted_ms"]) for p in body["series"]] == [
        (355_000, 55_000),
        (60_000, 60_000),
        (415_000, 0),
    ]


async def test_runs_met_uses_each_runs_version(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["target_ms_and_runs_met"]
    await seed(db, case)
    body = await timing(client)
    assert body == case["expected"]
    assert [(t["key"], t["target_ms"], t["runs_met"]) for t in body["lap_types"]] == [
        ("inhale", 120_000, 2),
        ("hold", None, 1),
        ("rest", None, 0),
    ]


async def test_cycles_are_served_per_point(db: AsyncSession, client: httpx.AsyncClient) -> None:
    case = CASES["cycles"]
    await seed(db, case)
    assert [p["cycles"] for p in (await timing(client))["series"]] == [2, 2, 1, 3, 2, 0, 2]


def test_every_v4_case_runs_through_the_endpoint() -> None:
    assert {c["name"] for c in _FILE["cases_v4"]} <= set(CASES)
    assert len(CASES) == len(VECTORS) + len(_FILE["cases_v4"])
