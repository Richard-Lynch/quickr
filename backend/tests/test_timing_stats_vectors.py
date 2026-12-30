"""Timing stats vectors: ``shared/fixtures/timing-stats-vectors.json``.

Generated from ``app/services/timing_stats.py`` (docs/specs/timers.md §9.1, timers2.md §7.4,
run-epic.md §1.4, §1.6, §1.7): a topic's versions (each one's timer: steps and lap types) and
entries in, its timing stats out. ``cases`` are the cases of stats v3, whose inputs hold no bad
data and no targets; ``cases_v4`` are the bad-data, cycle and target cases of stats v4, kept in
their own list so a port still on v3 keeps running ``cases`` (it reads past the v4 output keys).
The PWA's and the iOS app's timing chart
models check their ports against these, and ``getTopicTiming`` (T-STATS) must answer the
same for the same entries. ``QUICKR_UPDATE_VECTORS=1`` (``make vectors``) rewrites the file;
otherwise the committed file must match.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Any

from app.schemas.questions import Timer as Timer_v2
from app.services import run_fold, timing_stats
from app.services.run_fold import LapType, Pause, Step, Timer
from tests.spec_cases import timing_stats_v3_cases
from tests.vectors import FIXTURES_DIR, check_or_write, dump_cases

PATH = FIXTURES_DIR / "timing-stats-vectors.json"
GENERATOR_VERSION = 4

T0 = run_fold.parse_instant("2026-10-01T07:00:00Z")
DAY = 24 * 60 * 60 * 1000

SHOWER = Step("shower", "Shower")
BREAKFAST = Step("breakfast", "Breakfast")
DRESS = Step("dress", "Get dressed")
ROUTINE = [SHOWER, BREAKFAST, DRESS]
CIG = LapType("cig", "Cig")
RUN, REST = LapType("run", "Run"), LapType("rest", "Rest")


def entry_id(n: int) -> str:
    return f"0d000000-0000-4000-8000-{n:012d}"


def run(
    n: int,
    parts: list[tuple[Step | None, float]],
    *,
    skipped: tuple[str, ...] = (),
    pauses: tuple[tuple[int, int], ...] = (),
    steps: list[Step] | None = None,
    laps: Sequence[LapType] = (),
    names: Sequence[str | None] = (),
    bad: Sequence[int] = (),
    excluded: bool = False,
    version: int | None = None,
) -> dict[str, Any]:
    """Entry ``n``, started on day ``n`` at T0: ``parts`` are (step or lap, seconds long, to the ms);
    ``pauses`` are (seconds from the start, seconds long). ``steps`` are the run version's steps
    (by default the steps it timed and skipped, so it is complete unless it skipped one);
    ``laps`` its lap types, which type and label its laps (timers2.md §3.2). Stats v4:
    ``names`` is the lap type each part names (by position; none: by rotation), ``bad`` the
    indexes of the parts flagged as bad data, ``excluded`` the entry's own flag and ``version``
    the topic version it was recorded on (left out: the current one)."""
    if steps is None:
        steps = [s for s, _ in parts if s is not None] + [Step(k, k) for k in skipped]
    start = T0 + n * DAY
    ends: list[tuple[Step | None, int]] = []
    at = start
    for step, seconds in parts:
        at += round(seconds * 1000)
        ends.append((step, at))
    timing = run_fold.make_timing(
        start,
        ends,
        skipped,
        [Pause(start + s * 1000, start + (s + d) * 1000) for s, d in pauses],
        timer=Timer(steps, laps),
        lap_types=names,
        excluded=[i in bad for i in range(len(parts))],
    )
    run_fold.check_timing(timing)
    out: dict[str, Any] = {
        "entry_id": entry_id(n),
        "captured_at": run_fold.format_instant(timing.ended_at),
        "timing": run_fold.timing_json(timing),
    }
    if excluded:
        out["excluded"] = True
    if version is not None:
        out["version"] = version
    return out


def untimed(n: int) -> dict[str, Any]:
    return {"entry_id": entry_id(n), "captured_at": run_fold.format_instant(T0 + n * DAY), "timing": None}


def timer_json(timer: Timer | None) -> dict[str, Any] | None:
    """A version's timer as a topic version serves it: the normalised ``Timer`` v2 output."""
    if timer is None:
        return None
    sent = {
        "steps": [{"key": s.key, "label": s.label} for s in timer.steps],
        "laps": [
            {"key": t.key, "label": t.label} | ({} if t.target_ms is None else {"target_ms": t.target_ms})
            for t in timer.laps
        ],
    }
    out: dict[str, Any] = Timer_v2.model_validate(sent).model_dump(mode="json")
    return out


def to_timer(d: dict[str, Any] | None) -> Timer | None:
    if d is None:
        return None
    return Timer(
        steps=[Step(s["key"], s["label"]) for s in d["steps"]],
        laps=[LapType(t["key"], t["label"], t.get("target_ms")) for t in d["laps"]],
    )


def steps_only(**versions: list[Step] | None) -> dict[int, Timer | None]:
    return {int(n[1:]): None if s is None else Timer(s) for n, s in versions.items()}


ONE_VERSION = steps_only(v1=ROUTINE)
NO_STEPS = steps_only(v1=[])
RENAMED = Timer(laps=(CIG,))
TIKTOK = Timer(laps=(RUN, REST))

# name -> (versions, current version, entries)
CASES: dict[str, tuple[dict[int, Timer | None], int, list[dict[str, Any]]]] = {
    "empty": (ONE_VERSION, 1, []),
    "one-run": (ONE_VERSION, 1, [run(1, [(SHOWER, 240), (BREAKFAST, 600), (DRESS, 180)])]),
    "odd-median": (
        NO_STEPS,
        1,
        [run(1, [(None, 300)]), run(2, [(None, 100)]), run(3, [(None, 200)])],
    ),
    "even-median-floors": (
        NO_STEPS,
        1,
        [run(1, [(None, 300)]), run(2, [(None, 101)]), run(3, [(None, 200)]), run(4, [(None, 400)])],
    ),
    "even-median-floors-milliseconds": (
        NO_STEPS,
        1,
        [run(1, [(None, 0.001)]), run(2, [(None, 0.002)])],
    ),
    "skipped-steps": (
        ONE_VERSION,
        1,
        [
            run(1, [(SHOWER, 240), (BREAKFAST, 600), (DRESS, 180)]),
            run(2, [(BREAKFAST, 500), (DRESS, 100)], skipped=("shower",)),
            run(3, [(SHOWER, 200), (BREAKFAST, 700), (DRESS, 200)]),
            run(4, [(SHOWER, 300), (DRESS, 90)], skipped=("breakfast",)),
        ],
    ),
    "stopped-before-the-last-step": (
        ONE_VERSION,
        1,
        [
            run(1, [(SHOWER, 240), (BREAKFAST, 600)], steps=ROUTINE),
            run(2, [(SHOWER, 300), (BREAKFAST, 700), (DRESS, 100)], steps=ROUTINE),
        ],
    ),
    "all-runs-incomplete": (
        ONE_VERSION,
        1,
        [run(1, [(BREAKFAST, 500), (DRESS, 100)], skipped=("shower",))],
    ),
    "laps": (
        ONE_VERSION,
        1,
        [
            run(1, [(SHOWER, 240), (None, 30), (BREAKFAST, 600), (DRESS, 180), (None, 45)]),
            run(2, [(SHOWER, 200), (BREAKFAST, 500), (DRESS, 100)]),
            run(3, [(SHOWER, 210), (BREAKFAST, 520), (None, 10), (DRESS, 120)]),
        ],
    ),
    "pauses": (
        NO_STEPS,
        1,
        [
            run(1, [(None, 600)], pauses=((60, 120),)),
            run(2, [(None, 100), (None, 500)], pauses=((50, 100), (300, 7))),
            run(3, [(None, 400)]),
            run(4, [(None, 50)], pauses=((10, 0),)),
        ],
    ),
    "renamed-and-removed-steps": (
        steps_only(
            v1=[Step("shower", "Shower"), Step("brekkie", "Brekkie"), Step("teeth", "Teeth")],
            v2=[Step("brekkie", "Breakfast"), Step("shower", "Wash")],
            v3=[Step("shower", "Wash"), Step("brekkie", "Breakfast")],
        ),
        3,
        [
            run(
                1,
                [
                    (Step("shower", "Shower"), 240),
                    (Step("brekkie", "Brekkie"), 600),
                    (Step("teeth", "Teeth"), 90),
                ],
            ),
            run(2, [(Step("brekkie", "Breakfast"), 550), (Step("shower", "Wash"), 250)]),
            run(3, [(Step("shower", "Wash"), 230)], skipped=("brekkie",)),
            run(4, [(Step("ghost", "Gone"), 30)]),
        ],
    ),
    "versions-sort-as-numbers": (
        steps_only(v2=[Step("shower", "Old label")], v10=[Step("shower", "New label")]),
        10,
        [run(1, [(Step("shower", "Old label"), 60)])],
    ),
    "timing-turned-off": (
        steps_only(v1=ROUTINE, v2=None),
        2,
        [run(1, [(SHOWER, 240), (BREAKFAST, 600), (DRESS, 180)])],
    ),
    "untimed-entries-ignored": (
        NO_STEPS,
        1,
        [untimed(1), run(2, [(None, 100)]), untimed(3), run(4, [(None, 300)])],
    ),
    "series-order-by-captured-at": (
        NO_STEPS,
        1,
        [run(5, [(None, 100)]), run(2, [(None, 300)]), run(3, [(None, 200)])],
    ),
    "series-tie-on-captured-at-by-entry-id": (
        NO_STEPS,
        1,
        # Both end at day 3 + 100 s; listed with the higher id first.
        [run(3, [(None, 100)]), run(2, [(None, 24 * 60 * 60 + 100)])],
    ),
    # timers2.md §7.4: lap types
    "lap_types_one": (
        {1: RENAMED},
        1,
        [
            run(1, [(None, 30), (None, 50), (None, 40)], laps=RENAMED.laps),
            run(2, [(None, 20)], laps=RENAMED.laps),
        ],
    ),
    "lap_types_cycle": (
        {1: TIKTOK},
        1,
        [
            run(1, [(None, 60), (None, 20), (None, 70), (None, 25), (None, 65)], laps=TIKTOK.laps),
            run(2, [(None, 55), (None, 30)], laps=TIKTOK.laps, pauses=((10, 5),)),
        ],
    ),
    "lap_types_renamed_across_versions": (
        {
            1: Timer(laps=(LapType("cig", "Ciggie"), LapType("vape", "Vape"))),
            2: Timer(laps=(LapType("cig", "Cig"),)),
            3: Timer(laps=(LapType("puff", "Puff"), LapType("cig", "Cigarette"))),
        },
        3,
        [
            run(1, [(None, 10), (None, 20)], laps=(LapType("cig", "Ciggie"), LapType("vape", "Vape"))),
            run(2, [(None, 15)], laps=(LapType("cig", "Cig"),)),
            run(3, [(None, 5), (None, 25)], laps=(LapType("puff", "Puff"), LapType("cig", "Cigarette"))),
        ],
    ),
    "lap_types_untyped_mixed": (
        {1: Timer(), 2: Timer(steps=(SHOWER,), laps=(LapType("shower_lap", "Rinse"),)), 3: TIKTOK},
        3,
        [
            run(1, [(None, 40), (None, 50)]),  # untyped laps: only the v1 `laps` bucket
            run(2, [(SHOWER, 200), (None, 30)], laps=(LapType("shower_lap", "Rinse"),)),
            run(3, [(None, 60), (None, 10)], laps=TIKTOK.laps),
        ],
    ),
    "lap_types_in_series": (
        {1: TIKTOK, 2: Timer(steps=(Step("run", "Run step"),))},
        2,
        [
            run(1, [(None, 60), (None, 20), (None, 70)], laps=TIKTOK.laps),
            # A step whose key equals a lap type's: keyed separately (timers2.md §7.4).
            run(2, [(Step("run", "Run step"), 90), (None, 15)]),
            run(3, [(None, 45), (None, 35)], laps=TIKTOK.laps),
        ],
    ),
}


MIN = 60
INHALE, HOLD, EXHALE, BREAK = (
    LapType("inhale", "Inhale", 2 * MIN * 1000),
    LapType("hold", "Hold"),
    LapType("exhale", "Exhale"),
    LapType("rest", "Rest"),
)
SMOKE = Timer(laps=(INHALE, HOLD, EXHALE, BREAK))
# v1: Inhale's target is one minute and Hold has one too; v2 (current): Inhale's is two, Hold's is gone.
SMOKE_V1 = Timer(laps=(LapType("inhale", "Breathe in", MIN * 1000), LapType("hold", "Hold", 30_000), BREAK))
WARM_UP = Timer(steps=(SHOWER, DRESS), laps=(RUN, REST))


def bowl(n: int, parts: list[tuple[str, float]], **kwargs: Any) -> dict[str, Any]:
    """A Smoke run whose laps each name their type: ``parts`` are (lap type key, seconds)."""
    kwargs.setdefault("laps", SMOKE.laps)
    return run(n, [(None, seconds) for _, seconds in parts], names=[key for key, _ in parts], **kwargs)


# Stats v4 (run-epic.md §1.4, §1.6, §1.7): name -> (versions, current version, entries).
CASES_V4: dict[str, tuple[dict[int, Timer | None], int, list[dict[str, Any]]]] = {
    # §1.4: an excluded entry is a run, has its point, and feeds nothing else.
    "excluded_entry": (
        {1: TIKTOK},
        1,
        [
            run(1, [(None, 60), (None, 20)], laps=TIKTOK.laps),
            run(2, [(None, 600), (None, 300)], laps=TIKTOK.laps, pauses=((10, 5),), excluded=True),
            run(3, [(None, 80), (None, 30)], laps=TIKTOK.laps),
        ],
    ),
    "excluded_entry_with_steps": (
        ONE_VERSION,
        1,
        [
            run(1, [(SHOWER, 240), (BREAKFAST, 600), (DRESS, 180)]),
            run(2, [(BREAKFAST, 5000), (DRESS, 1000)], skipped=("shower",), excluded=True),
            run(3, [(SHOWER, 200), (BREAKFAST, 700), (DRESS, 200), (None, 40)]),
        ],
    ),
    "every_entry_excluded": (
        {1: TIKTOK},
        1,
        [
            run(1, [(None, 60), (None, 20)], laps=TIKTOK.laps, excluded=True),
            run(2, [(None, 70), (None, 25)], laps=TIKTOK.laps, excluded=True),
        ],
    ),
    # §1.4: an excluded lap leaves its type's numbers, the lap sum, the point's lap_types and
    # counted_ms; the run's active_ms keeps it, and the run total is over counted_ms.
    "excluded_lap": (
        {1: TIKTOK},
        1,
        [
            run(1, [(None, 60), (None, 20), (None, 300), (None, 25)], laps=TIKTOK.laps, bad=(2,)),
            run(2, [(None, 50), (None, 30)], laps=TIKTOK.laps),
        ],
    ),
    "excluded_step": (
        {1: WARM_UP},
        1,
        [
            run(
                1,
                [(SHOWER, 240), (DRESS, 900), (None, 60)],
                steps=[SHOWER, DRESS],
                laps=WARM_UP.laps,
                bad=(1,),
            ),
            run(2, [(SHOWER, 200), (DRESS, 100), (None, 70)], steps=[SHOWER, DRESS], laps=WARM_UP.laps),
        ],
    ),
    # A type or a step seen only in excluded segments keeps its row, with nothing in it.
    "excluded_only_segments_of_a_key": (
        {1: WARM_UP},
        1,
        [
            run(
                1,
                [(SHOWER, 240), (DRESS, 900), (None, 60), (None, 500)],
                steps=[SHOWER, DRESS],
                laps=WARM_UP.laps,
                bad=(1, 3),
            ),
        ],
    ),
    "counted_ms": (
        {1: SMOKE},
        1,
        [
            # The last lap ran five minutes with no tap (an automatic end flags it).
            bowl(
                1, [("inhale", 30), ("hold", 10), ("exhale", 20), ("rest", 300)], bad=(3,), pauses=((5, 5),)
            ),
            bowl(2, [("inhale", 40), ("exhale", 20)]),
            bowl(3, [("inhale", 400), ("rest", 15)], bad=(0, 1)),  # every lap flagged: counted 0
        ],
    ),
    # §1.6: a cycle starts at each lap of the first type, and at the first lap.
    "cycles": (
        {1: SMOKE, 2: WARM_UP, 3: RENAMED, 4: SMOKE},
        4,
        [
            bowl(1, [("inhale", 30), ("rest", 10), ("inhale", 20), ("hold", 5), ("exhale", 8), ("rest", 12)]),
            bowl(2, [("inhale", 30), ("inhale", 20)]),  # two in a row: two cycles
            bowl(3, [("hold", 30), ("exhale", 20), ("rest", 5)]),  # no Inhale: the first lap starts one
            bowl(
                4, [("rest", 30), ("inhale", 20), ("rest", 5), ("inhale", 9)], bad=(1,)
            ),  # a flagged lap still starts its cycle
            # Steps belong to no cycle; laps after them rotate Run, Rest, Run.
            run(
                5,
                [(SHOWER, 100), (DRESS, 50), (None, 60), (None, 20), (None, 70)],
                steps=[SHOWER, DRESS],
                laps=WARM_UP.laps,
                version=2,
            ),
            run(6, [(None, 30), (None, 50)], laps=RENAMED.laps, version=3),  # one lap type: no cycles
            bowl(7, [("inhale", 30), ("rest", 10), ("inhale", 20)], excluded=True),  # counted on its point
        ],
    ),
    # §1.7: a run meets the target of its own version; the row shows the current version's.
    "target_ms_and_runs_met": (
        {1: SMOKE_V1, 2: SMOKE},
        2,
        [
            bowl(1, [("inhale", 60), ("hold", 30), ("rest", 5)], laps=SMOKE_V1.laps, version=1),  # both met
            bowl(2, [("inhale", 59.999), ("hold", 29), ("rest", 5)], laps=SMOKE_V1.laps, version=1),
            bowl(3, [("inhale", 90), ("rest", 5)]),  # v2: under two minutes
            bowl(4, [("inhale", 70), ("rest", 5), ("inhale", 50), ("rest", 5)]),  # summed: met exactly
            bowl(5, [("inhale", 70), ("rest", 5), ("inhale", 200), ("rest", 5)], bad=(2,)),  # flagged: 70
            bowl(6, [("inhale", 500), ("rest", 5)], excluded=True),  # bad data meets nothing
        ],
    ),
}
assert not set(CASES_V4) & set(CASES)
ALL_CASES = CASES | CASES_V4


def to_entry(d: dict[str, Any]) -> timing_stats.TimedEntry:
    return timing_stats.TimedEntry(
        entry_id=d["entry_id"],
        captured_at=run_fold.parse_instant(d["captured_at"]),
        timing=None if d["timing"] is None else run_fold.timing_from_json(d["timing"]),
        excluded=d.get("excluded", False),
        version=d.get("version"),
    )


def stats_json(t: timing_stats.TopicTiming) -> dict[str, Any]:
    return {
        "runs": t.runs,
        "excluded_runs": t.excluded_runs,
        "complete_runs": t.complete_runs,
        "total": {"best_ms": t.total.best_ms, "median_ms": t.total.median_ms, "mean_ms": t.total.mean_ms},
        "steps": [
            {
                "key": s.key,
                "label": s.label,
                "current": s.current,
                "done": s.done,
                "skipped": s.skipped,
                "best_ms": s.best_ms,
                "median_ms": s.median_ms,
                "mean_ms": s.mean_ms,
            }
            for s in t.steps
        ],
        "lap_types": [
            {
                "key": lt.key,
                "label": lt.label,
                "laps": lt.laps,
                "best_ms": lt.best_ms,
                "median_ms": lt.median_ms,
                "mean_ms": lt.mean_ms,
                "target_ms": lt.target_ms,
                "runs_met": lt.runs_met,
            }
            for lt in t.lap_types
        ],
        "laps": {
            "runs_with_laps": t.laps.runs_with_laps,
            "median_ms": t.laps.median_ms,
            "mean_ms": t.laps.mean_ms,
        },
        "paused": {"runs_with_pauses": t.paused.runs_with_pauses, "median_ms": t.paused.median_ms},
        "series": [
            {
                "entry_id": p.entry_id,
                "captured_at": run_fold.format_instant(p.captured_at),
                "started_at": run_fold.format_instant(p.started_at),
                "active_ms": p.active_ms,
                "paused_ms": p.paused_ms,
                "complete": p.complete,
                "steps": dict(p.steps),
                "lap_types": dict(p.lap_types),
                "excluded": p.excluded,
                "counted_ms": p.counted_ms,
                "cycles": p.cycles,
            }
            for p in t.series
        ],
    }


def compute(name: str) -> timing_stats.TopicTiming:
    versions, current, entries = ALL_CASES[name]
    return timing_stats.timing_stats([to_entry(e) for e in entries], versions, current)


def build() -> dict[str, Any]:
    return {
        "meta": {
            "generator": "backend/tests/test_timing_stats_vectors.py",
            "generator_version": GENERATOR_VERSION,
            "semantics": [
                "docs/specs/timers.md §9.1 and timers2.md §7.4 (lap types). Durations are integer "
                "milliseconds of active time. Entries "
                "with timing null are ignored entirely.",
                "complete = timing.complete (the version has no steps, or every step has a segment and none "
                "was skipped; computed when the timing is made). total.best_ms, "
                "median_ms and mean_ms are over complete runs' active_ms only; null when there are none.",
                "median: the middle value of the sorted values, or floor((a + b) / 2) of the two middle "
                "ones. mean: floor(sum / n).",
                "versions keys are version numbers as strings: order them as numbers; each value is "
                "that version's timer (a normalised Timer v2), or null when timing is off. "
                "steps: every key seen in range (a segment's step, or in skipped); the current version's "
                "keys first in its step order, then the rest by key (code point order). done = runs with "
                "a segment for the key, skipped = runs that skipped it; best, median and mean over the "
                "done segments' active_ms, from every run (complete or not). label: the key's label in "
                "the latest version that has it, else its latest segment's label. current: the key is in "
                "the current version (versions[current_version], null when timing is off).",
                "lap_types: one row per lap-type key with a lap segment in range (segment.lap_type), the "
                "current version's lap types first in its order, then the rest by key; label from the "
                "latest version that has the key; laps = the count of its lap segments over every timed "
                "run; best, median and mean over those segments' active_ms. Untyped laps (lap_type null) "
                "count only toward `laps`. Lap-type and step buckets are keyed separately: a lap type "
                "whose key equals a step's never joins that step's row, nor the other way round.",
                "laps: per run, lap_ms = sum of its lap segments' active_ms; runs_with_laps, median and "
                "mean over the runs with at least one lap segment.",
                "paused: runs_with_pauses = runs with paused_ms > 0 (a zero-length pause doesn't count); "
                "median of their paused_ms.",
                "series: one point per timed entry, by (captured_at, entry_id); steps maps each step "
                "segment's key to its active_ms; lap_types maps each lap type to the sum of its lap "
                "segments' "
                "active_ms in that run (untyped laps left out).",
                "Stats v4 (run-epic.md §1.4, §1.6, §1.7). `cases` hold no bad data and no targets, so "
                "a v3 port computes their v3 keys unchanged; `cases_v4` need the rules below. An entry "
                "may carry `excluded` (absent: false) and `version` (absent: current_version). A "
                "version's lap type may carry `target_ms`.",
                "Bad data. runs counts every timed entry; excluded_runs those with `excluded`. An "
                "excluded entry has its series point (excluded: true, its own numbers) and feeds "
                "nothing else: not complete_runs, total, steps (done, skipped or the label), lap_types, "
                "laps, paused or runs_met. Of the other entries, a segment with `excluded` is left out "
                "of its step's done and durations, its lap type's laps and durations, the run's lap sum "
                "(a run whose every lap is excluded has no laps here), and the point's steps and "
                "lap_types. A step or lap type seen only in excluded segments keeps its row: done or "
                "laps 0, best, median and mean null.",
                "counted_ms = active_ms minus the excluded segments' active_ms (on every point, an "
                "excluded entry's too). total.best_ms, median_ms and mean_ms are over the counted_ms of "
                "the complete runs that aren't excluded; complete_runs is their count. A point's "
                "active_ms never changes.",
                "cycles (on every point): the run's segments in order under the lap types of the "
                "entry's own version; a cycle starts at every lap whose lap_type is that version's "
                "first lap type, and at the first lap; steps start none; with fewer than two lap types, "
                "or a version that isn't timed, 0. Excluded laps count as laps.",
                "target_ms: the lap type's target in the current version (null: none, or the type "
                "isn't in it). runs_met: the entries that aren't excluded whose own version gives the "
                "type a target and whose point's lap_types value for it (0 when absent) is >= that "
                "target.",
            ],
        },
        "cases": [case_json(name) for name in CASES],
        "cases_v4": [case_json(name) for name in CASES_V4],
    }


def case_json(name: str) -> dict[str, Any]:
    versions, current, entries = ALL_CASES[name]
    return {
        "name": name,
        "versions": {str(n): timer_json(t) for n, t in versions.items()},
        "current_version": current,
        "entries": entries,
        "expected": stats_json(compute(name)),
    }


def test_timing_stats_vectors_match_committed() -> None:
    check_or_write(PATH, dump_cases(build()))


def test_vectors_cover_timers2() -> None:
    """timers2.md §7.4: every v3 case the spec names is present (the list is read from the
    spec); the generator has moved on to version 4 (run-epic.md §1.10)."""
    built = build()
    names = {c["name"] for c in built["cases"]}
    missing = [name for name in timing_stats_v3_cases() if name not in names]
    assert not missing, missing
    assert built["meta"]["generator_version"] == 4


def test_vectors_cover_the_spec() -> None:
    """timers.md §13.1: empty; one run; even and odd medians; skipped steps; laps; pauses;
    renamed and removed steps across versions; untimed entries ignored."""
    empty = compute("empty")
    assert (empty.runs, empty.total.best_ms, empty.steps, empty.series) == (0, None, (), ())
    assert compute("one-run").total.median_ms == 1020_000
    assert compute("odd-median").total.median_ms == 200_000
    assert compute("even-median-floors").total.median_ms == 250_000
    assert compute("even-median-floors-milliseconds").total.median_ms == 1
    assert compute("even-median-floors").total.mean_ms == 250_250
    skipped = compute("skipped-steps")
    assert (skipped.runs, skipped.complete_runs, skipped.total.best_ms) == (4, 2, 1020_000)
    assert {s.key: (s.done, s.skipped) for s in skipped.steps} == {
        "shower": (3, 1),
        "breakfast": (3, 1),
        "dress": (4, 0),
    }
    assert compute("all-runs-incomplete").total.best_ms is None
    laps = compute("laps").laps
    assert (laps.runs_with_laps, laps.median_ms, laps.mean_ms) == (2, 42_500, 42_500)
    paused = compute("pauses").paused
    assert (paused.runs_with_pauses, paused.median_ms) == (2, 113_500)
    stopped_early = compute("stopped-before-the-last-step")
    assert (stopped_early.complete_runs, stopped_early.total.best_ms) == (1, 1100_000)
    assert compute("versions-sort-as-numbers").steps[0].label == "New label"
    renamed = compute("renamed-and-removed-steps").steps
    assert [(s.key, s.label, s.current) for s in renamed] == [
        ("shower", "Wash", True),
        ("brekkie", "Breakfast", True),
        ("ghost", "Gone", False),
        ("teeth", "Teeth", False),
    ]
    assert [s.current for s in compute("timing-turned-off").steps] == [False, False, False]
    assert compute("untimed-entries-ignored").runs == 2
    assert [p.entry_id for p in compute("series-order-by-captured-at").series] == [
        entry_id(2),
        entry_id(3),
        entry_id(5),
    ]
    tie = compute("series-tie-on-captured-at-by-entry-id").series
    assert tie[0].captured_at == tie[1].captured_at
    assert [p.entry_id for p in tie] == [entry_id(2), entry_id(3)]


def test_v3_vectors_do_what_their_names_say() -> None:
    """timers2.md §7.4, one assert group per case."""

    def rows(name: str) -> list[tuple[str, str, int, int | None, int | None, int | None]]:
        return [(t.key, t.label, t.laps, t.best_ms, t.median_ms, t.mean_ms) for t in compute(name).lap_types]

    assert rows("lap_types_one") == [("cig", "Cig", 4, 20_000, 35_000, 35_000)]
    assert compute("lap_types_one").laps.runs_with_laps == 2  # the v1 bucket is unchanged
    assert rows("lap_types_cycle") == [
        ("run", "Run", 4, 50_000, 62_500, 61_250),  # active time: run 2's first lap was paused 5 s
        ("rest", "Rest", 3, 20_000, 25_000, 25_000),
    ]
    assert [(k, label, n) for k, label, n, *_ in rows("lap_types_renamed_across_versions")] == [
        ("puff", "Puff", 1),  # the current version's types first
        ("cig", "Cigarette", 3),  # its label from the latest version that has it
        ("vape", "Vape", 1),  # then historic ones by key
    ]
    mixed = compute("lap_types_untyped_mixed")
    assert [t.key for t in mixed.lap_types] == ["run", "rest", "shower_lap"]
    assert sum(t.laps for t in mixed.lap_types) == 3  # run 1's two untyped laps are not in a type
    assert mixed.laps.runs_with_laps == 3
    series = compute("lap_types_in_series")
    assert [(dict(p.steps), dict(p.lap_types)) for p in series.series] == [
        ({}, {"run": 130_000, "rest": 20_000}),
        ({"run": 90_000}, {}),
        ({}, {"run": 45_000, "rest": 35_000}),
    ]
    assert [(s.key, s.label, s.done) for s in series.steps] == [("run", "Run step", 1)]  # keyed separately
    assert [(t.key, t.laps) for t in series.lap_types] == [("rest", 2), ("run", 3)]


def test_v4_vectors_do_what_their_names_say() -> None:
    """run-epic.md §1.4, §1.6, §1.7, one assert group per case."""
    entry = compute("excluded_entry")
    assert (entry.runs, entry.excluded_runs, entry.complete_runs) == (3, 1, 2)
    assert (entry.total.best_ms, entry.total.mean_ms) == (80_000, 95_000)
    assert [(t.key, t.laps, t.best_ms) for t in entry.lap_types] == [("run", 2, 60_000), ("rest", 2, 20_000)]
    assert (entry.laps.runs_with_laps, entry.paused.runs_with_pauses) == (2, 0)
    assert [(p.excluded, p.active_ms, p.counted_ms) for p in entry.series] == [
        (False, 80_000, 80_000),
        (True, 895_000, 895_000),  # its own numbers, on its point only
        (False, 110_000, 110_000),
    ]
    steps = compute("excluded_entry_with_steps")
    assert {s.key: (s.done, s.skipped) for s in steps.steps} == {
        "shower": (2, 0),
        "breakfast": (2, 0),
        "dress": (2, 0),
    }
    none = compute("every_entry_excluded")
    assert (none.runs, none.excluded_runs, none.complete_runs) == (2, 2, 0)
    assert (none.total.best_ms, none.steps, none.lap_types, len(none.series)) == (None, (), (), 2)

    lap = compute("excluded_lap")
    assert [(t.key, t.laps, t.best_ms, t.mean_ms) for t in lap.lap_types] == [
        ("run", 2, 50_000, 55_000),  # the 300 s Run is left out
        ("rest", 3, 20_000, 25_000),
    ]
    assert [(p.active_ms, p.counted_ms, dict(p.lap_types)) for p in lap.series] == [
        (405_000, 105_000, {"run": 60_000, "rest": 45_000}),
        (80_000, 80_000, {"run": 50_000, "rest": 30_000}),
    ]
    assert (lap.total.best_ms, lap.total.mean_ms, lap.laps.mean_ms) == (80_000, 92_500, 92_500)
    step = compute("excluded_step")
    assert [(s.key, s.done, s.best_ms) for s in step.steps] == [("shower", 2, 200_000), ("dress", 1, 100_000)]
    assert [dict(p.steps) for p in step.series] == [
        {"shower": 240_000},
        {"shower": 200_000, "dress": 100_000},
    ]
    only = compute("excluded_only_segments_of_a_key")
    assert [(s.key, s.done, s.best_ms) for s in only.steps] == [("shower", 1, 240_000), ("dress", 0, None)]
    assert [(t.key, t.laps, t.best_ms, t.median_ms, t.mean_ms) for t in only.lap_types] == [
        ("run", 1, 60_000, 60_000, 60_000),
        ("rest", 0, None, None, None),
    ]

    counted = compute("counted_ms")
    assert [(p.active_ms, p.counted_ms) for p in counted.series] == [
        (355_000, 55_000),  # active time: the first lap was paused 5 s
        (60_000, 60_000),
        (415_000, 0),
    ]
    assert (counted.total.best_ms, counted.total.median_ms) == (0, 55_000)
    assert counted.laps.runs_with_laps == 2  # run 3 has no counted lap

    assert [p.cycles for p in compute("cycles").series] == [2, 2, 1, 3, 2, 0, 2]

    target = compute("target_ms_and_runs_met")
    assert [(t.key, t.label, t.target_ms, t.runs_met) for t in target.lap_types] == [
        ("inhale", "Inhale", 120_000, 2),  # run 1 (its own one-minute target) and run 4
        ("hold", "Hold", None, 1),  # no target now; run 1 met the one it had
        ("rest", "Rest", None, 0),
    ]
