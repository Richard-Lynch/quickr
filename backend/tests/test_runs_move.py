"""``move`` over the API (docs/specs/lap-move.md §3.2, §3.4, §5.2): the server write path.

The fold's windows and provenance are the vectors' job (``run-fold-vectors.json``, also run
through the endpoint by ``test_api_runs.py``); these cases pin what the server does around
them: storage and echo of ``to``, validation, replays, the late-merge rules per run state, the
change log and the Live Activity push. The server clock is frozen at ``NOW`` (``test_api_runs``).
"""

from __future__ import annotations

from datetime import timedelta
from typing import Any
from uuid import UUID, uuid4

import httpx
import pytest
from sqlalchemy import update

from app.db import get_sessionmaker
from app.models import Run, RunEvent
from app.services import run_fold
from app.services.push import live_activity
from tests.fake_apns import FakeApns, token
from tests.test_api_runs import (
    NOW,
    REQUIRED,
    T0,
    Driver,
    frozen_clock,
    head,
    log_rows,
    timed,
)
from tests.test_live_activity import aps, device, to, update_token
from tests.test_runs_reopen import entry, stopped_run, ts

PHONE_A, PHONE_B = token(0xA), token(0xB)


@pytest.fixture(autouse=True)
def _clock(monkeypatch: pytest.MonkeyPatch) -> None:
    frozen_clock(monkeypatch, NOW)


def moved(result: dict[str, Any], event_id: str) -> dict[str, Any]:
    out: dict[str, Any] = next(e for e in result["run"]["events"] if e["id"] == event_id)
    return out


def spans(segments: list[dict[str, Any]]) -> list[tuple[str, str, int]]:
    return [(s["started_at"], s["ended_at"], s["active_ms"]) for s in segments]


# --- live (an open run) -----------------------------------------------------------------------------


async def test_move_a_lap_on_an_open_run(client: httpx.AsyncClient) -> None:
    run = Driver(client, await timed(client))
    await run.start()
    e1, e2 = str(uuid4()), str(uuid4())
    await run.tap("lap", 60, id=e1, seg=0)
    await run.tap("lap", 120, id=e2, seg=1)
    before = await head()
    move = str(uuid4())
    result = await run.tap("move", 130, id=move, target=e1, to=ts(50))
    assert result["event"] == {"id": move, "effect": "applied", "reason": None}
    assert result["entry"] is None
    out = moved(result, move)
    assert (out["type"], out["target"], out["to"]) == ("move", e1, ts(50))
    # Other events echo no `to`.
    assert {e["to"] for e in result["run"]["events"] if e["id"] != move} == {None}
    state = result["run"]["state"]
    # One boundary, both sides: lap 1 ends and lap 2 starts at the new instant (§3.3).
    assert spans(state["segments"]) == [(ts(0), ts(50), 50_000), (ts(50), ts(120), 70_000)]
    assert [s["label"] for s in state["segments"]] == ["Lap 1", "Lap 2"]
    assert state["open"]["started_at"] == ts(120)
    assert await log_rows(before) == [("run", "upsert", run.id)]

    # The open segment's start (its opener e2) moves too; the open clock follows it.
    again = await run.tap("move", 140, target=e2, to=ts(110))
    assert again["event"]["effect"] == "applied"
    assert again["run"]["state"]["open"]["started_at"] == ts(110)
    assert spans(again["run"]["state"]["segments"])[-1] == (ts(50), ts(110), 60_000)
    assert (await run.get())["state"] == again["run"]["state"]


async def test_a_move_outside_its_window_is_void_out_of_range(client: httpx.AsyncClient) -> None:
    run = Driver(client, await timed(client))
    await run.start()
    e1, e2 = str(uuid4()), str(uuid4())
    await run.tap("lap", 60, id=e1, seg=0)
    await run.tap("lap", 120, id=e2, seg=1)
    before = await head()
    across = await run.tap("move", 130, target=e2, to=ts(50))  # before its previous boundary
    assert across["event"]["reason"] == "out_of_range"
    future = await run.tap("move", 130, target=e2, to=ts(135))  # later than the move's own at
    assert future["event"]["reason"] == "out_of_range"
    assert spans(future["run"]["state"]["segments"]) == [(ts(0), ts(60), 60_000), (ts(60), ts(120), 60_000)]
    assert await log_rows(before) == [("run", "upsert", run.id)] * 2  # a void event on an open run


async def test_a_move_on_a_finishing_run_is_a_run_upsert(client: httpx.AsyncClient) -> None:
    run = Driver(client, await timed(client, questions=REQUIRED))
    await run.start()
    lap = str(uuid4())
    await run.tap("lap", 60, id=lap, seg=0)
    assert (await run.tap("stop", 90))["run"]["status"] == "finishing"
    before = await head()
    result = await run.tap("move", 100, target=lap, to=ts(45))
    assert (result["event"]["effect"], result["run"]["status"], result["entry"]) == (
        "applied",
        "finishing",
        None,
    )
    assert spans(result["run"]["state"]["segments"]) == [(ts(0), ts(45), 45_000), (ts(45), ts(90), 45_000)]
    assert await log_rows(before) == [("run", "upsert", run.id)]
    # The finish makes the entry with the moved times.
    done = await run.tap("finish", 110, answers={"mood": 5})
    assert spans(done["entry"]["timing"]["segments"]) == [(ts(0), ts(45), 45_000), (ts(45), ts(90), 45_000)]


# --- a stopped run (§3.4) ---------------------------------------------------------------------------


async def test_a_move_on_a_stopped_run_is_a_late_merge(client: httpx.AsyncClient) -> None:
    run, _ = await stopped_run(client)  # a lap at 60, stopped at 90
    lap = next(e["id"] for e in (await run.get())["events"] if e["type"] == "lap")
    revision = (await run.get())["revision"]
    before = await head()
    result = await run.tap("move", 200, target=lap, to=ts(45))  # after the stop: no after_stop
    assert result["event"]["effect"] == "applied"
    saved = result["entry"]
    assert (saved["revision"], saved["captured_at"]) == (2, ts(90))
    assert spans(saved["timing"]["segments"]) == [(ts(0), ts(45), 45_000), (ts(45), ts(90), 45_000)]
    # Not an edit: the run can still be resumed and take late taps.
    assert (result["run"]["edited"], saved["timing"]["edited"]) == (False, False)
    assert (result["run"]["status"], result["run"]["revision"]) == ("stopped", revision + 1)
    assert await log_rows(before) == [("entry", "upsert", run.id)]  # the entry only, never the run
    assert await entry(client, run) == saved


async def test_a_late_move_has_no_7_day_bound(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    run, _ = await stopped_run(client)
    lap = next(e["id"] for e in (await run.get())["events"] if e["type"] == "lap")
    later = T0 + timedelta(days=30)
    frozen_clock(monkeypatch, later)
    result = await run.tap("move", (later - T0).total_seconds(), target=lap, to=ts(30))
    assert result["event"]["effect"] == "applied"
    assert result["entry"]["revision"] == 2
    assert spans(result["entry"]["timing"]["segments"])[0] == (ts(0), ts(30), 30_000)


async def test_a_move_after_an_edit_is_void_run_edited(client: httpx.AsyncClient) -> None:
    run, _ = await stopped_run(client)
    lap = next(e["id"] for e in (await run.get())["events"] if e["type"] == "lap")
    async with get_sessionmaker()() as db:  # what T-EDIT's PATCH sets (test_api_run_edit.py)
        await db.execute(update(Run).where(Run.id == UUID(run.id)).values(edited=True))
        await db.commit()
    saved = await entry(client, run)
    before = await head()
    result = await run.tap("move", 200, target=lap, to=ts(45))
    assert result["event"] == {"id": result["event"]["id"], "effect": "void", "reason": "run_edited"}
    assert await entry(client, run) == saved
    assert await log_rows(before) == []  # a void late event on a stopped run logs nothing


async def test_a_move_after_the_entry_is_deleted_is_void_entry_deleted(client: httpx.AsyncClient) -> None:
    run, _ = await stopped_run(client)
    lap = next(e["id"] for e in (await run.get())["events"] if e["type"] == "lap")
    assert (await client.delete(f"/entries/{run.id}")).status_code == 204
    before = await head()
    result = await run.tap("move", 200, target=lap, to=ts(45))
    assert (result["event"]["effect"], result["event"]["reason"]) == ("void", "entry_deleted")
    assert result["entry"] is None
    assert await log_rows(before) == []


async def test_a_move_on_a_discarded_run_is_void_already_closed(client: httpx.AsyncClient) -> None:
    run = Driver(client, await timed(client))
    await run.start()
    lap = str(uuid4())
    await run.tap("lap", 60, id=lap, seg=0)
    assert (await run.tap("discard", 90))["run"]["status"] == "discarded"
    before = await head()
    result = await run.tap("move", 100, target=lap, to=ts(45))
    assert (result["event"]["effect"], result["event"]["reason"]) == ("void", "already_closed")
    assert await log_rows(before) == []


# --- the wire (§3.2) --------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("kind", "fields", "loc"),
    [
        ("move", {"to": "2026-10-23T08:00:30Z"}, "target"),
        ("move", {"target": "00000000-0000-4000-8000-000000000001"}, "to"),
        ("lap", {"seg": 0, "to": "2026-10-23T08:00:30Z"}, "to"),
        ("remove", {"target": "00000000-0000-4000-8000-000000000001", "to": "2026-10-23T08:00:30Z"}, "to"),
        ("move", {"target": "00000000-0000-4000-8000-000000000001", "to": "1999-12-31T00:00:00Z"}, "to"),
        ("move", {"target": "00000000-0000-4000-8000-000000000001", "to": "2026-10-23T08:00:30"}, "to"),
    ],
)
async def test_move_fields_are_checked(
    client: httpx.AsyncClient, kind: str, fields: dict[str, Any], loc: str
) -> None:
    run = Driver(client, await timed(client))
    await run.start()
    before = await head()
    r = await run.tap(kind, 60, status=422, **fields)
    assert r["code"] == "invalid_request"
    assert [e["loc"] for e in r["errors"]] == [["body", loc]]
    assert await log_rows(before) == []


async def test_to_is_stored_truncated_to_the_millisecond(client: httpx.AsyncClient) -> None:
    run = Driver(client, await timed(client))
    await run.start()
    lap = str(uuid4())
    await run.tap("lap", 60, id=lap, seg=0)
    move = str(uuid4())
    result = await run.tap("move", 70, id=move, target=lap, to=ts(50.0004))
    assert moved(result, move)["to"] == "2026-10-23T08:00:50Z"
    async with get_sessionmaker()() as db:
        row = await db.get(RunEvent, UUID(move))
        assert row is not None
        assert row.to_at is not None
        assert run_fold.to_ms(row.to_at) == run_fold.to_ms(T0) + 50_000


async def test_a_replay_compares_to(client: httpx.AsyncClient) -> None:
    run = Driver(client, await timed(client))
    await run.start()
    lap = str(uuid4())
    await run.tap("lap", 60, id=lap, seg=0)
    move = str(uuid4())
    first = await run.tap("move", 70, id=move, target=lap, to=ts(50))
    # The same move again (to the same millisecond): the current result, nothing changes.
    before = await head()
    again = await run.tap("move", 70, id=move, target=lap, to=ts(50.0002))
    assert again == first
    assert await log_rows(before) == []
    # The same id with another `to` is another event.
    r = await run.tap("move", 70, id=move, target=lap, to=ts(51), status=409)
    assert r["code"] == "event_conflict"
    r = await run.tap("lap", 70, id=move, seg=1, status=409)  # and without one
    assert r["code"] == "event_conflict"
    assert await log_rows(before) == []


# --- Live Activity (§3.4, §3.6) ---------------------------------------------------------------------


async def test_every_applied_move_pushes_the_whole_content_state(
    client: httpx.AsyncClient, fake_apns: FakeApns
) -> None:
    """A closed pause whose end moves across the open segment's start: the open segment's
    paused time changes, in the push."""
    topic = await timed(client)
    run = Driver(client, topic)
    await run.start()
    pause, resume = str(uuid4()), str(uuid4())
    await run.tap("pause", 20, id=pause)
    await run.tap("resume", 40, id=resume, pause_id=pause)
    await run.tap("lap", 60, seg=0)
    a = await update_token(client, 1, PHONE_A, topic["id"], run.id)
    b = await update_token(client, 2, PHONE_B, topic["id"], run.id)
    fake_apns.sent.clear()

    result = await run.tap("move", 80, target=resume, to=ts(70), device=device(PHONE_A))
    assert result["event"]["effect"] == "applied"
    state = result["run"]["state"]
    assert [(p["start"], p["end"]) for p in state["pauses"]] == [(ts(20), ts(70))]
    assert to(fake_apns, a) == []  # the moving device updates its own activity
    [sent] = to(fake_apns, b)
    assert aps(sent)["event"] == "update"
    pushed = aps(sent)["content-state"]
    assert (pushed["seg"], pushed["seg_started_at"], pushed["revision"]) == (
        1,
        (T0 + timedelta(seconds=60)).timestamp(),
        result["run"]["revision"],
    )
    assert (pushed["paused_ms_before_seg"], pushed["paused_ms_in_seg"]) == (40_000, 10_000)
    # The whole state, recomputed from the run's state after the move.
    expected = live_activity.content_state(
        run.id, result["run"]["revision"], state, None, now=run_fold.to_ms(NOW)
    )
    assert pushed == expected

    # A void move pushes nothing.
    fake_apns.sent.clear()
    void = await run.tap("move", 90, target=resume, to=ts(10), device=device(PHONE_A))
    assert void["event"]["reason"] == "out_of_range"
    assert to(fake_apns, b) == []
    # Another applied move pushes again.
    await run.tap("move", 95, target=pause, to=ts(25), device=device(PHONE_A))
    [again] = to(fake_apns, b)
    assert aps(again)["content-state"]["paused_ms_before_seg"] == 35_000
    assert (await run.get())["state"]["effects"][pause] == {"effect": "applied", "reason": None}
