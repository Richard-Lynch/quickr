"""The automatic end (docs/specs/run-epic.md §1.6): the server stops a run stuck on one stage for
its timer's ``auto_end_ms``. ``shared/fixtures/run-auto-end-vectors.json`` (server only: clients
never compute it) pins when a run is due; the rest drives the real scheduler pass.
"""

from __future__ import annotations

import asyncio
import dataclasses
from datetime import datetime, timedelta
from typing import Any
from uuid import UUID, uuid4

import httpx
import pytest
from sqlalchemy import text

from app.db import get_sessionmaker
from app.services import run_fold, scheduler
from app.services import runs as run_svc
from app.services.run_fold import Timer
from tests.test_api_runs import NOW, SMOKE, Driver, at, entry_of, frozen_clock, timed
from tests.test_run_fold_vectors import DAY, START, T0, auto_stop, carry_on, ev, lap, timer_of, to_event
from tests.vectors import FIXTURES_DIR, check_or_write, dump_cases

PATH = FIXTURES_DIR / "run-auto-end-vectors.json"
GENERATOR_VERSION = 1
RUN = START["id"]
LIMIT_MS = 300_000
S = 1000
T0_DT = run_fold.from_ms(T0)


@pytest.fixture(autouse=True)
def _clock(monkeypatch: pytest.MonkeyPatch) -> None:
    frozen_clock(monkeypatch, NOW)  # the start-age bound, as in test_api_runs


# name -> (the run's events in arrival order, "now" in seconds from T0). The timer is the fold
# vectors' `smoke` with auto_end_ms 300000.
CASES: dict[str, tuple[list[dict[str, Any]], float]] = {
    # Any stage, not only Rest: five minutes on a Hold.
    "auto_end_any_lap_type": ([START, lap(1, 60, 0, "hold")], 360),
    "auto_end_one_second_early": ([START, lap(1, 60, 0, "hold")], 359),
    "auto_end_first_segment": ([START], 300),
    "auto_end_paused_never_due": ([START, lap(1, 60, 0), ev(2, "pause", 100)], 10 * DAY),
    # The tick at 400 would have found the lap of 60 due, but a pause stamped 200 arrived first.
    "auto_end_late_pause_before_tick_is_not_due": ([START, lap(1, 60, 0), ev(2, "pause", 200)], 400),
    # The same pause arriving after the automatic stop: a late merge; the run stays stopped.
    "auto_end_late_pause_after_stop_is_late_merge": (
        [START, lap(1, 60, 0), auto_stop(2, 360), ev(3, "pause", 200)],
        400,
    ),
    # A resume at 250 is activity: the limit runs from it.
    "auto_end_deadline_moves_with_resume": (
        [START, lap(1, 60, 0), ev(2, "pause", 100), ev(3, "resume", 250, pause=2)],
        400,
    ),
    # R6: two Carry ons of the same stop at different instants give different limits.
    "auto_end_rearm_differs_by_reopen_instant": (
        [START, lap(1, 60, 0), auto_stop(2, 360), carry_on(3, 2, 7200)],
        7400,
    ),
    "auto_end_rearm_differs_by_reopen_instant_later": (
        [START, lap(1, 60, 0), auto_stop(2, 360), carry_on(3, 2, 14400)],
        7400,
    ),
    "auto_end_repeated_carry_on": (
        [
            START,
            lap(1, 60, 0),
            auto_stop(2, 360),
            carry_on(3, 2, 1000),
            auto_stop(4, 1300),
            carry_on(5, 4, 2000),
        ],
        2300,
    ),
}


def smoke_timer() -> Timer:
    return Timer(laps=timer_of("smoke").laps, auto_end_ms=LIMIT_MS)


def evaluate(events: list[dict[str, Any]], now: float) -> dict[str, Any]:
    state = run_fold.fold(RUN, smoke_timer(), [to_event(e) for e in events])
    due_at = run_fold.auto_end_at(state, smoke_timer())
    return {
        "status": state.status,
        "last_activity_at": None
        if state.last_activity_at is None
        else run_fold.format_instant(state.last_activity_at),
        "auto_end_at": None if due_at is None else run_fold.format_instant(due_at),
        "due": due_at is not None and due_at <= T0 + round(now * S),
        "effects": {k: {"effect": v.effect, "reason": v.reason} for k, v in state.effects.items()},
        "pauses": [run_fold.pause_json(p) for p in state.pauses],
    }


def build() -> dict[str, Any]:
    return {
        "meta": {
            "generator": "backend/tests/test_auto_end.py",
            "generator_version": GENERATOR_VERSION,
            "run_id": RUN,
            "auto_end_ms": LIMIT_MS,
            "semantics": [
                "docs/specs/run-epic.md §1.6. Server only: clients never compute or send an automatic "
                "stop. Fold `events` (as run-fold-vectors.json) over the `smoke` timer with auto_end_ms. "
                "auto_end_at = last_activity_at + auto_end_ms while the status is running, else null "
                "(a paused or closed run is never due). due = auto_end_at is not null and <= now.",
            ],
        },
        "cases": [
            {
                "name": name,
                "events": events,
                "now": run_fold.format_instant(T0 + round(now * S)),
                "expected": evaluate(events, now),
            }
            for name, (events, now) in CASES.items()
        ],
    }


def test_run_auto_end_vectors_match_committed() -> None:
    check_or_write(PATH, dump_cases(build()))


def result(name: str) -> dict[str, Any]:
    return evaluate(*CASES[name])


def sec(text: str | None) -> float | None:
    return None if text is None else (run_fold.parse_instant(text) - T0) / S


def test_auto_end_any_lap_type() -> None:
    """Due exactly at the limit, on any open segment: a lap of any type, or the start's."""
    assert (sec(result("auto_end_any_lap_type")["auto_end_at"]), result("auto_end_any_lap_type")["due"]) == (
        360,
        True,
    )
    assert result("auto_end_one_second_early")["due"] is False
    assert (
        sec(result("auto_end_first_segment")["auto_end_at"]),
        result("auto_end_first_segment")["due"],
    ) == (300, True)


def test_auto_end_paused_never_due() -> None:
    out = result("auto_end_paused_never_due")
    assert (out["status"], out["auto_end_at"], out["due"]) == ("paused", None, False)


def test_auto_end_late_pause_before_tick_is_not_due() -> None:
    out = result("auto_end_late_pause_before_tick_is_not_due")
    assert (out["status"], out["due"]) == ("paused", False)


def test_auto_end_late_pause_after_stop_is_late_merge() -> None:
    """R1: the pause applies inside the stopped run (the stop ends it); nothing reopens."""
    out = result("auto_end_late_pause_after_stop_is_late_merge")
    assert (out["status"], out["due"]) == ("stopped", False)
    assert [e["effect"] for e in out["effects"].values()] == ["applied"] * 4
    assert [(sec(p["start"]), sec(p["end"])) for p in out["pauses"]] == [(200, 360)]


def test_auto_end_deadline_moves_with_resume() -> None:
    out = result("auto_end_deadline_moves_with_resume")
    assert (sec(out["last_activity_at"]), sec(out["auto_end_at"]), out["due"]) == (250, 550, False)


def test_auto_end_rearm_differs_by_reopen_instant() -> None:
    early = result("auto_end_rearm_differs_by_reopen_instant")
    late = result("auto_end_rearm_differs_by_reopen_instant_later")
    assert (sec(early["auto_end_at"]), sec(late["auto_end_at"])) == (7500, 14700)
    assert (early["due"], late["due"]) == (False, False)


def test_auto_end_repeated_carry_on() -> None:
    out = result("auto_end_repeated_carry_on")
    assert (out["status"], sec(out["last_activity_at"]), sec(out["auto_end_at"]), out["due"]) == (
        "running",
        2000,
        2300,
        True,
    )


# --- the scheduler's pass ---------------------------------------------------------------------


async def tick(seconds: float) -> int:
    async with get_sessionmaker()() as db:
        return await run_svc.auto_end_tick(db, at=T0_DT + timedelta(seconds=seconds))


async def smoke_run(client: httpx.AsyncClient) -> Driver:
    run = Driver(client, await timed(client, "Smoke", timer=SMOKE))
    await run.start()
    return run


async def test_the_tick_stops_a_due_run_backdated_to_the_due_instant(client: httpx.AsyncClient) -> None:
    run = await smoke_run(client)
    await run.tap("lap", 60, seg=0, lap_type="hold")
    assert await tick(359) == 0
    assert (await run.get())["status"] == "running"
    assert await tick(1000) == 1  # late: the stop is still at the due instant
    out = await run.get()
    stop = out["events"][-1]
    assert (out["status"], out["ended_at"]) == ("stopped", at(360).replace("+00:00", "Z"))
    assert (stop["type"], stop["auto"], stop["source"], stop["effect"]) == ("stop", True, "auto", "applied")
    assert UUID(stop["id"]) != UUID(run.id)
    entry = await entry_of(client, run)
    assert (entry["timing"]["auto_ended"], entry["captured_at"]) == (True, out["ended_at"])
    assert await tick(2000) == 0  # nothing left to end, and no second stop
    assert len((await run.get())["events"]) == len(out["events"])


async def test_the_tick_leaves_paused_runs_and_timers_without_a_limit(client: httpx.AsyncClient) -> None:
    paused = await smoke_run(client)
    await paused.tap("pause", 10)
    plain = Driver(client, await timed(client, "Plain"))
    await plain.start()
    assert await tick(10 * DAY) == 0
    assert ((await paused.get())["status"], (await plain.get())["status"]) == ("paused", "running")
    # A resume rearms it: due five minutes after the resume, not after the start.
    pause_id = (await paused.get())["events"][-1]["id"]
    await paused.tap("resume", 1000, pause_id=pause_id)
    assert await tick(1299) == 0
    assert await tick(1300) == 1
    assert (await paused.get())["ended_at"] == at(1300).replace("+00:00", "Z")


async def test_late_lap_after_auto_stop_leaves_new_run_alone(client: httpx.AsyncClient) -> None:
    """R3: run 1 auto-ends, run 2 starts, a late lap for run 1 arrives: a late merge or
    ``after_stop``. Run 1 stays stopped and run 2 is untouched."""
    first = await smoke_run(client)
    assert await tick(300) == 1
    second = Driver(client, first.topic)
    await second.start(400)
    before = await second.get()
    merged = await first.tap("lap", 100, seg=0, lap_type="hold")  # stamped before the stop
    assert (merged["event"]["effect"], merged["run"]["status"]) == ("applied", "stopped")
    assert [s["label"] for s in merged["entry"]["timing"]["segments"]] == ["Inhale 1", "Hold 1"]
    void = await first.tap("lap", 350, seg=1)  # stamped after it
    assert (void["event"]["effect"], void["event"]["reason"]) == ("void", "after_stop")
    assert (await first.get())["status"] == "stopped"
    assert await second.get() == before


async def test_carry_on_gets_a_fresh_limit(client: httpx.AsyncClient) -> None:
    """R6: after Carry on the run is due five minutes after the reopen, and can end again."""
    run = await smoke_run(client)
    assert await tick(300) == 1
    stop = (await run.get())["state"]["terminal_id"]
    await run.tap("reopen", 5000, target=stop, gap="active")
    assert await tick(5299) == 0
    assert await tick(5300) == 1
    out = await run.get()
    stops = [e for e in out["events"] if e["type"] == "stop"]
    assert [(e["auto"], e["effect"]) for e in stops] == [(True, "applied"), (True, "applied")]
    assert len({e["id"] for e in stops}) == 2  # fresh ids: no derived id to collide
    entry = await entry_of(client, run)
    assert (entry["timing"]["paused_ms"], entry["timing"]["active_ms"]) == (0, 5_300_000)


async def test_the_due_check_is_made_under_the_lock(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """R1: a tap that lands between the tick's read and its write is seen: the run is refolded
    under the writer lock, so a lap stamped a second ago means it isn't due."""
    run = await smoke_run(client)
    listed = run_svc.auto_end_candidates

    async def candidates_then_a_tap(db: Any) -> list[UUID]:
        ids = await listed(db)
        await run.tap("lap", 299, seg=0)
        return ids

    monkeypatch.setattr(run_svc, "auto_end_candidates", candidates_then_a_tap)
    assert await tick(300) == 0
    assert (await run.get())["status"] == "running"


async def test_the_server_stop_of_a_closed_run_stores_nothing(client: httpx.AsyncClient) -> None:
    run = await smoke_run(client)
    await run.tap("stop", 10)
    async with get_sessionmaker()() as db:
        assert await run_svc.record_server_stop(db, UUID(run.id), datetime.fromisoformat(at(20))) is None
        assert await run_svc.auto_end(db, uuid4()) is None
    assert [e["type"] for e in (await run.get())["events"]] == ["start", "stop"]


async def test_auto_end_uses_the_server_clock(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    run = await smoke_run(client)
    frozen_clock(monkeypatch, T0_DT + timedelta(seconds=299))
    async with get_sessionmaker()() as db:
        assert await run_svc.auto_end_tick(db) == 0
    frozen_clock(monkeypatch, T0_DT + timedelta(seconds=300))
    async with get_sessionmaker()() as db:
        assert await run_svc.auto_end_tick(db) == 1
    assert (await run.get())["status"] == "stopped"


async def test_the_scheduler_loop_ends_due_runs_even_when_reminders_fail(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The scheduler's loop runs the automatic end after the reminders, in its own session, so a
    failing reminder pass doesn't stop runs from ending (and the reverse)."""
    run = await smoke_run(client)
    frozen_clock(monkeypatch, T0_DT + timedelta(seconds=300))

    async def boom(*_: Any, **__: Any) -> int:
        raise RuntimeError("boom")

    monkeypatch.setattr(scheduler, "tick", boom)
    task = asyncio.create_task(scheduler.run_forever(0.01))
    try:
        async with asyncio.timeout(5):
            while (await run.get())["status"] != "stopped":  # noqa: ASYNC110
                await asyncio.sleep(0.01)
        assert not task.done()
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
    assert (await entry_of(client, run))["timing"]["auto_ended"] is True


# --- one run can't hold the pass up -----------------------------------------------------------


async def two_due_runs(client: httpx.AsyncClient) -> tuple[Driver, Driver]:
    first = await smoke_run(client)
    second = Driver(client, await timed(client, "Smoke two", timer=SMOKE))
    await second.start()
    return first, second


async def test_a_failing_run_does_not_stop_the_others(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """A run whose end raises is logged and skipped, on every tick, and the rest still end."""
    first, second = await two_due_runs(client)
    real = run_svc.auto_end

    async def poisoned(db: Any, run_id: UUID, **kwargs: Any) -> Any:
        if str(run_id) == first.id:
            await db.execute(text("SELECT 1"))  # leaves a transaction open, as a real failure would
            raise RuntimeError("secret payload text")
        return await real(db, run_id, **kwargs)

    monkeypatch.setattr(run_svc, "auto_end", poisoned)
    assert await tick(300) == 1
    assert ((await first.get())["status"], (await second.get())["status"]) == ("running", "stopped")
    assert f"automatic end of run {first.id} failed: RuntimeError" in caplog.text
    assert "secret payload text" not in caplog.text  # the type only: an error's text can carry values
    assert await tick(400) == 0  # still failing, still not in the way
    monkeypatch.setattr(run_svc, "auto_end", real)
    assert await tick(500) == 1
    assert (await first.get())["ended_at"] == at(300).replace("+00:00", "Z")


async def test_a_failing_push_leaves_the_run_ended_and_the_pass_running(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    first, second = await two_due_runs(client)

    async def boom(*_: Any, **__: Any) -> None:
        raise RuntimeError("push failed")

    monkeypatch.setattr(run_svc, "after_run_event", boom)
    assert await tick(300) == 2
    assert ((await first.get())["status"], (await second.get())["status"]) == ("stopped", "stopped")
    assert caplog.text.count("pushes after the automatic end of run") == 2


async def test_the_pass_does_not_swallow_cancellation(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    await smoke_run(client)

    async def cancelled(*_: Any, **__: Any) -> None:
        raise asyncio.CancelledError

    monkeypatch.setattr(run_svc, "auto_end", cancelled)
    with pytest.raises(asyncio.CancelledError):
        await tick(300)


async def test_an_automatic_stop_is_stored_on_a_run_at_its_event_limit(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The limit refuses a client's event; the server's stop is the terminal one and is exempt,
    or a full run could never end by itself."""
    monkeypatch.setattr(run_svc, "MAX_RUN_EVENTS", 3)
    run = await smoke_run(client)
    await run.tap("lap", 10, seg=0)
    await run.tap("lap", 20, seg=1)
    refused = await run.tap("lap", 30, seg=2, status=422)
    assert refused["code"] == "run_too_many_events"
    assert await tick(320) == 1
    out = await run.get()
    assert (out["status"], len(out["events"]), out["events"][-1]["auto"]) == ("stopped", 4, True)
    assert out["ended_at"] == at(320).replace("+00:00", "Z")


async def test_the_automatic_stop_is_never_past_the_runs_maximum_length(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Activity just before the 7-day limit puts the due instant past it: the stop is stored at
    the limit, where any stop is still accepted, not refused on every tick."""
    week = run_fold.MAX_RUN_MS // S
    run = await smoke_run(client)
    pause = str(uuid4())
    await run.tap("pause", 10, id=pause)
    frozen_clock(monkeypatch, T0_DT + timedelta(days=8))
    await run.tap("resume", week - 100, pause_id=pause)
    assert await tick(week + 199) == 0  # due at the resume plus five minutes
    assert await tick(week + 200) == 1
    out = await run.get()
    assert (out["status"], out["ended_at"]) == ("stopped", at(week).replace("+00:00", "Z"))


async def test_a_boundary_moved_near_the_limit_still_leaves_room_for_the_stop(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A resume can't be moved past the run's maximum length, so the clamped stop never lands
    before the run's last activity (and never undoes an accepted move on the next fold)."""
    week = run_fold.MAX_RUN_MS // S
    run = await smoke_run(client)
    pause, resume = str(uuid4()), str(uuid4())
    await run.tap("pause", 10, id=pause)
    frozen_clock(monkeypatch, T0_DT + timedelta(days=8))
    await run.tap("resume", week - 100, id=resume, pause_id=pause)
    past = await run.tap("move", week + 120, target=resume, to=at(week + 60))
    assert (past["event"]["effect"], past["event"]["reason"]) == ("void", "out_of_range")
    assert (await run.tap("move", week - 10, target=resume, to=at(week - 50)))["event"]["effect"] == "applied"
    assert await tick(week + 250) == 1
    out = await run.get()
    assert (out["status"], out["ended_at"]) == ("stopped", at(week).replace("+00:00", "Z"))
    effects = {e["id"]: e["effect"] for e in out["events"]}
    assert effects[resume] == "applied"
    assert [p["end"] for p in out["state"]["pauses"]] == [at(week - 50).replace("+00:00", "Z")]


async def test_no_automatic_stop_before_the_runs_last_activity(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """Should a state ever put its last activity past the limit, nothing is written: a stop
    before that activity would silently undo it."""
    run = await smoke_run(client)
    real = run_svc._fold

    def late(*args: Any, **kwargs: Any) -> run_fold.RunState:
        state = real(*args, **kwargs)
        return dataclasses.replace(state, last_activity_at=state.started_at + run_fold.MAX_RUN_MS + 60 * S)

    monkeypatch.setattr(run_svc, "_fold", late)
    assert await tick(8 * DAY) == 0
    assert (await run.get())["status"] == "running"
    assert f"automatic end of run {run.id} skipped" in caplog.text


# --- run-epic.md §4.4: the stats stream's acceptance, by name ------------------------------------


async def timing_of(client: httpx.AsyncClient, run: Driver) -> dict[str, Any]:
    r = await client.get(f"/topics/{run.topic['slug']}/timing")
    assert r.status_code == 200, r.text
    out: dict[str, Any] = r.json()
    return out


async def test_tick_stops_due_run_once(client: httpx.AsyncClient) -> None:
    run = await smoke_run(client)
    assert await tick(299) == 0
    assert await tick(300) == 1
    events = (await run.get())["events"]
    assert [e["type"] for e in events] == ["start", "stop"]
    for later in (300, 301, 10 * DAY):  # the same tick again, and later ones: nothing more
        assert await tick(later) == 0
    assert (await run.get())["events"] == events


async def test_tick_backdates_the_stop_to_the_due_instant(client: httpx.AsyncClient) -> None:
    """The tick that finds the run may be hours late (a phone that was offline): the stop, the
    run's end and the entry's ``captured_at`` are all the due instant."""
    run = await smoke_run(client)
    await run.tap("lap", 100, seg=0)
    assert await tick(6 * 3600) == 1
    out = await run.get()
    due = at(400).replace("+00:00", "Z")
    assert (out["events"][-1]["at"], out["ended_at"]) == (due, due)
    entry = await entry_of(client, run)
    assert (entry["captured_at"], entry["timing"]["ended_at"], entry["timing"]["active_ms"]) == (
        due,
        due,
        400_000,
    )


@pytest.mark.parametrize("lap_type", ["inhale", "hold", "exhale", "rest"])
async def test_any_lap_type_is_due(client: httpx.AsyncClient, lap_type: str) -> None:
    """The owner's rule (O2): stuck on any stage, not only Rest."""
    run = await smoke_run(client)
    await run.tap("lap", 60, seg=0, lap_type=lap_type)
    assert await tick(359) == 0
    assert await tick(360) == 1
    segments = (await entry_of(client, run))["timing"]["segments"]
    assert (segments[-1]["lap_type"], segments[-1]["active_ms"]) == (lap_type, 300_000)


async def test_paused_run_is_not_due(client: httpx.AsyncClient) -> None:
    run = await smoke_run(client)
    await run.tap("pause", 10)
    assert await tick(7 * DAY) == 0
    out = await run.get()
    assert (out["status"], out["state"]["last_activity_at"]) == ("paused", at(0).replace("+00:00", "Z"))


async def test_auto_stop_excludes_stuck_lap_while_stopped(client: httpx.AsyncClient) -> None:
    """D7: while the automatic end stands, the stuck lap is bad data (derived, no event): out of
    its type's numbers and of ``counted_ms``. Carry on clears it; flagging it back is honoured."""
    run = await smoke_run(client)
    await run.tap("lap", 60, seg=0, lap_type="rest")
    assert await tick(360) == 1
    out = await run.get()
    assert not [e for e in out["events"] if e["type"] == "exclude"]
    timing = (await entry_of(client, run))["timing"]
    assert (timing["auto_ended"], [s["excluded"] for s in timing["segments"]]) == (True, [False, True])
    stats = await timing_of(client, run)
    point = stats["series"][0]
    assert (point["active_ms"], point["counted_ms"], point["lap_types"]) == (
        360_000,
        60_000,
        {"inhale": 60_000},
    )
    assert [(t["key"], t["laps"], t["best_ms"]) for t in stats["lap_types"]] == [
        ("inhale", 1, 60_000),
        ("rest", 0, None),
    ]
    assert (stats["runs"], stats["excluded_runs"], stats["total"]["best_ms"]) == (1, 0, 60_000)

    stop = out["state"]["terminal_id"]
    await run.tap("reopen", 400, target=stop, gap="active")
    await run.tap("stop", 420)
    timing = (await entry_of(client, run))["timing"]
    assert (timing["auto_ended"], [s["excluded"] for s in timing["segments"]]) == (False, [False, False])
    stats = await timing_of(client, run)
    assert (stats["series"][0]["counted_ms"], stats["lap_types"][1]["best_ms"]) == (420_000, 360_000)


async def test_reopened_run_gets_a_fresh_limit(client: httpx.AsyncClient) -> None:
    """D8: after Carry on the limit runs from the reopen, for either kind of gap."""
    run = await smoke_run(client)
    assert await tick(300) == 1
    await run.tap("reopen", 5000, target=(await run.get())["state"]["terminal_id"], gap="active")
    assert (await run.get())["state"]["last_activity_at"] == at(5000).replace("+00:00", "Z")
    assert await tick(5299) == 0
    assert await tick(5300) == 1
    await run.tap("reopen", 9000, target=(await run.get())["state"]["terminal_id"])  # the gap a pause
    assert await tick(9299) == 0
    assert await tick(9300) == 1
    assert (await run.get())["ended_at"] == at(9300).replace("+00:00", "Z")


async def test_stuck_inhale_does_not_meet_target(client: httpx.AsyncClient) -> None:
    """§1.6, §1.7: five forgotten minutes on Inhale never make its 2:00 target look met."""
    run = await smoke_run(client)  # the first lap is an Inhale; nothing else is tapped
    assert await tick(300) == 1
    stats = await timing_of(client, run)
    inhale = stats["lap_types"][0]
    assert (inhale["key"], inhale["target_ms"], inhale["runs_met"], inhale["laps"]) == (
        "inhale",
        120_000,
        0,
        0,
    )
    assert stats["series"][0]["counted_ms"] == 0
    # Carried on and stopped by hand, the same five minutes are real again, and meet it.
    await run.tap("reopen", 310, target=(await run.get())["state"]["terminal_id"], gap="active")
    await run.tap("stop", 320)
    inhale = (await timing_of(client, run))["lap_types"][0]
    assert (inhale["runs_met"], inhale["laps"], inhale["best_ms"]) == (1, 1, 320_000)


async def test_late_tap_after_auto_stop_is_after_stop_then_applies_after_carry_on(
    client: httpx.AsyncClient,
) -> None:
    """A tap from a device that was offline, stamped after the automatic stop: void ``after_stop``
    and the run stays stopped. After Carry on there is no terminal there, and the next fold
    applies it (effects are recomputed on every fold)."""
    run = await smoke_run(client)
    assert await tick(300) == 1
    lap_id = str(uuid4())
    late = await run.tap("lap", 350, seg=0, id=lap_id, lap_type="hold")
    assert (late["event"]["effect"], late["event"]["reason"]) == ("void", "after_stop")
    assert late["run"]["status"] == "stopped"
    carried = await run.tap("reopen", 400, target=late["run"]["state"]["terminal_id"], gap="active")
    effects = {e["id"]: e["effect"] for e in carried["run"]["events"]}
    assert effects[lap_id] == "applied"
    state = carried["run"]["state"]
    assert [(s["label"], s["ended_at"]) for s in state["segments"]] == [
        ("Inhale 1", at(350).replace("+00:00", "Z"))
    ]
    assert (state["open"]["label"], state["pauses"]) == ("Hold 1", [])


async def test_a_resume_moved_onto_the_limit_is_refused_so_the_stop_never_undoes_it(
    client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    """One rule for the limit itself (https://github.com/Richard-Lynch/quickr/pull/473#issuecomment-8223161924):
    a boundary is moved to strictly before start + 7 days, and the automatic stop is at most at
    start + 7 days, so the stop is always after every moved boundary and no accepted move turns
    ``out_of_range`` on the fold that follows it."""
    week = run_fold.MAX_RUN_MS // S
    run = await smoke_run(client)
    pause, resume = str(uuid4()), str(uuid4())
    await run.tap("pause", 10, id=pause)
    frozen_clock(monkeypatch, T0_DT + timedelta(days=8))
    await run.tap("resume", week - 100, id=resume, pause_id=pause)
    onto = await run.tap("move", week + 120, target=resume, to=at(week))
    assert (onto["event"]["effect"], onto["event"]["reason"]) == ("void", "out_of_range")
    before = await run.tap("move", week + 130, target=resume, to=at(week - 0.001))
    assert before["event"]["effect"] == "applied"
    assert await tick(week + 400) == 1  # due 5 min after the resume: clamped to the limit
    out = await run.get()
    assert (out["status"], out["ended_at"]) == ("stopped", at(week).replace("+00:00", "Z"))
    effects = {e["id"]: (e["effect"], e["reason"]) for e in out["events"]}
    assert effects[before["event"]["id"]] == ("applied", None)
    assert effects[onto["event"]["id"]] == ("void", "out_of_range")
    assert [p["end"] for p in out["state"]["pauses"]] == [at(week - 0.001).replace("+00:00", "Z")]
