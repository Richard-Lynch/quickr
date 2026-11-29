"""Backdate vectors: ``shared/fixtures/run-backdate-vectors.json``.

Generated from ``app/services/run_backdate.py``: a local view's events in arrival order, a
backdated tap's kind and ``now``, and what the floor, the range and the no-change check say
(docs/specs/lap-move.md §2.2). The PWA (``backdate.vectors.test.ts``) and the iOS app
(QuickrCore ``RunBackdateVectorTests``) must reach the same floor, range and check results.
``QUICKR_UPDATE_VECTORS=1`` (``make vectors``) rewrites the file; otherwise the committed file
must match.

Every case with a range checks its bottom, its midpoint and its top, which must pass (the
floor's sufficiency, §2.2); the ``below`` instants are at or under the floor and carry both the
bounded result (``range``) and the unbounded one (``why``): what such a tap would change.
"""

from __future__ import annotations

import random
import re
from typing import Any

import pytest

from app.services import run_backdate, run_fold
from app.services.run_backdate import BackdateKind
from tests.test_run_fold_vectors import DAY, RUN, START, TIMER_SETS, at, eid, ev, timer_of, to_event
from tests.vectors import FIXTURES_DIR, check_or_write, dump_cases

PATH = FIXTURES_DIR / "run-backdate-vectors.json"
GENERATOR_VERSION = 1
# The candidate tap's id: every case sends it, and it sorts after the cases' own ids.
TAP = "0e000000-0000-4000-8000-0000000000ca"
WEEK = 7 * DAY


def ms(seconds: float) -> int:
    return run_fold.parse_instant(at(seconds))


class Case:
    def __init__(
        self,
        timer: str,
        kind: BackdateKind,
        events: list[dict[str, Any]],
        now: float,
        below: list[float] | None = None,
        alert_floor: float | None = None,
    ) -> None:
        self.timer, self.kind, self.events, self.now = timer, kind, events, now
        self.below = below or []
        self.alert_floor = alert_floor


# name -> case. `below` lists instants (seconds after T0) at or under the floor, or outside the
# range, whose unbounded check documents a floor term.
CASES: dict[str, Case] = {
    "backdate-plain": Case("none", "lap", [START, ev(1, "lap", 60, seg=0)], 120, below=[50]),
    "backdate-queued-events-only": Case("none", "lap", [START, ev(1, "lap", 60, seg=0)], 90, below=[30]),
    "backdate-with-skip": Case(
        "three", "next", [START, ev(1, "skip", 30, seg=0, step="shower")], 100, below=[20]
    ),
    "backdate-lap-ignores-pauses": Case(
        "none", "lap", [START, ev(1, "pause", 30), ev(2, "resume", 40, pause=1)], 100
    ),
    "backdate-pause-after-pauses": Case(
        "none", "pause", [START, ev(1, "pause", 30), ev(2, "resume", 40, pause=1)], 100, below=[20, 35]
    ),
    "backdate-void-stale-lap": Case(
        "none", "lap", [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 70, seg=2)], 120, below=[65]
    ),
    "backdate-void-already-paused": Case(
        "none",
        "pause",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "pause", 35),
            ev(3, "resume", 40, pause=1),
            ev(4, "resume", 45, pause=2),
        ],
        100,
        below=[42],
    ),
    "backdate-void-resume-in-floor": Case(
        "none",
        "pause",
        [START, ev(1, "pause", 30), ev(2, "resume", 40, pause=1), ev(3, "resume", 50, pause=1)],
        100,
        below=[45],
    ),
    "backdate-remove-lap-ghost": Case(
        "none",
        "lap",
        [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 90, seg=1), ev(3, "remove", 100, target=2)],
        120,
        below=[95, 80],
    ),
    "backdate-remove-pause-not-in-floor": Case(
        "none",
        "pause",
        [START, ev(1, "pause", 30), ev(2, "resume", 40, pause=1), ev(3, "remove", 50, target=1)],
        100,
    ),
    "backdate-remove-reopened-stop": Case(
        "none",
        "lap",
        [START, ev(1, "stop", 50), ev(2, "reopen", 60, target=1), ev(3, "remove", 70, target=1)],
        100,
        below=[55],
    ),
    "backdate-reopen-gap-lap": Case(
        "none",
        "lap",
        [START, ev(1, "lap", 20, seg=0), ev(2, "stop", 50), ev(3, "reopen", 60, target=2)],
        100,
        below=[55],
    ),
    "backdate-reopen-gap-pause": Case(
        "none",
        "pause",
        [START, ev(1, "lap", 20, seg=0), ev(2, "stop", 50), ev(3, "reopen", 60, target=2)],
        100,
        below=[55],
    ),
    "backdate-pause-open-across-stop-reopen": Case(
        "none",
        "pause",
        [START, ev(1, "pause", 30), ev(2, "stop", 50), ev(3, "reopen", 60, target=2)],
        100,
        below=[40],
    ),
    "backdate-void-future-event-ignored": Case(
        "none", "lap", [START, ev(1, "lap", 60, seg=0), ev(2, "lap", WEEK + 60, seg=1)], 120
    ),
    "backdate-future-stale-lap-empty": Case(
        "none", "lap", [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 200, seg=5)], 120, below=[100]
    ),
    "backdate-applied-future-lap-empty": Case(
        "none", "lap", [START, ev(1, "lap", 200, seg=0)], 120, below=[100]
    ),
    "backdate-paused-lap-allowed": Case("none", "lap", [START, ev(1, "pause", 30)], 100),
    "backdate-paused-pause-not-offered": Case("none", "pause", [START, ev(1, "pause", 30)], 100, below=[50]),
    "backdate-stopped-not-offered": Case("none", "lap", [START, ev(1, "stop", 50)], 100, below=[40]),
    "backdate-next-not-offered-on-lap": Case("none", "next", [START], 100, below=[40]),
    "backdate-past-seven-days": Case(
        "none", "lap", [START, ev(1, "lap", WEEK - 10, seg=0)], WEEK + 60, below=[WEEK + 30]
    ),
    "backdate-past-seven-days-empty": Case("none", "lap", [START, ev(1, "lap", WEEK, seg=0)], WEEK + 60),
    "backdate-alert-floor": Case("none", "pause", [START], 100, below=[40], alert_floor=50),
    "backdate-open-segment-owner": Case(
        "tiktok", "lap", [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 120, seg=1)], 200
    ),
    "backdate-open-pause-owner": Case(
        "none", "lap", [START, ev(1, "lap", 20, seg=0), ev(2, "pause", 30)], 100, below=[10]
    ),
}


def fold_of(c: Case) -> tuple[list[run_fold.Event], run_fold.RunState]:
    events = [to_event(e) for e in c.events]
    return events, run_fold.fold(RUN, timer_of(c.timer), events)


def check_json(c: Case, t: int, *, bounded: bool) -> dict[str, Any]:
    events, state = fold_of(c)
    tap = run_backdate.candidate(c.kind, TAP, t, state)
    alert_floor = None if c.alert_floor is None else ms(c.alert_floor)
    result = run_backdate.check_backdate(
        RUN, timer_of(c.timer), events, tap, ms(c.now), alert_floor=alert_floor, bounded=bounded
    )
    return {"failure": result.failure, "event_id": result.event_id}


def case_json(name: str, c: Case) -> dict[str, Any]:
    events, state = fold_of(c)
    now = ms(c.now)
    alert_floor = None if c.alert_floor is None else ms(c.alert_floor)
    floor = run_backdate.backdate_floor(c.kind, state, events, alert_floor=alert_floor)
    bounds = run_backdate.backdate_range(c.kind, state, events, now, alert_floor=alert_floor)
    checks: list[dict[str, Any]] = []
    if bounds is not None:
        lo, hi = bounds
        checks += [
            {"at": run_fold.format_instant(t), **check_json(c, t, bounded=True)}
            for t in (lo, (lo + hi) // 2, hi)
        ]
    for seconds in c.below:
        t = ms(seconds)
        checks.append(
            {
                "at": run_fold.format_instant(t),
                **check_json(c, t, bounded=True),
                "why": check_json(c, t, bounded=False),
            }
        )
    return {
        "name": name,
        "timer": c.timer,
        "kind": c.kind,
        "events": c.events,
        "now": at(c.now),
        "alert_floor": None if c.alert_floor is None else at(c.alert_floor),
        "expected": {
            "offered": run_backdate.offered(c.kind, state),
            "floor": run_fold.format_instant(floor),
            "range": None if bounds is None else [run_fold.format_instant(b) for b in bounds],
            "seg": None if c.kind == "pause" or state.open is None else state.open.index,
            "checks": checks,
        },
    }


def build() -> dict[str, Any]:
    return {
        "meta": {
            "generator": "backend/tests/test_run_backdate_vectors.py",
            "generator_version": GENERATOR_VERSION,
            "run_id": RUN,
            "tap_id": TAP,
            "max_run_ms": run_fold.MAX_RUN_MS,
            "semantics": [
                "docs/specs/lap-move.md §2.2 (normative). Fold `events` (arrival order) with the run-fold "
                "vectors' fold v4 over timer_sets[case.timer]; instants are integer epoch milliseconds.",
                "offered(kind): the run is running or paused with an open segment, and: lap when the open "
                "segment is a lap or next_step is null; next when the open segment is a step and next_step "
                "is not null; pause when running.",
                "floor(lap|next) = max(start, at of every applied next/lap/skip/reopen, at of every applied "
                "remove whose target is a lap, at of every void next/lap/skip whose reason is stale or "
                "no_step). floor(pause) = max(start, at of every applied pause/resume/reopen, at of every "
                "void pause/resume whose reason is already_paused, not_paused or stale, alert_floor).",
                "range = [floor + 1, min(now, start + max_run_ms)], both inclusive; null when empty or "
                "not offered. seg = open.index for lap and next, null for pause.",
                "check(t): the tap {id: tap_id, type: kind, at: t, seg} against the events. Failures in "
                "order: not_offered; range (bounded checks only); not_applied (the tap's own effect in "
                "fold(events + tap) is not applied); effect_changed (the first event, in fold(events) "
                "effects order, whose effect or reason differs; event_id names it); segment_owner "
                "(lap/next: fold(events)'s closed segments must be a prefix of the new ones by (event_id, "
                "opened_by, started_at, ended_at), with exactly one more, spanning [old open.started_at, "
                "t], and open.index + 1 opening at t; pause: the same closed segments and the same open "
                "index and started_at); pause_owner (the closed pauses must be equal with their ids, and "
                "paused_since must be t for pause, unchanged for lap/next). `why` is the check without "
                "the range condition.",
            ],
        },
        "timer_sets": TIMER_SETS,
        "cases": [case_json(name, c) for name, c in CASES.items()],
    }


def test_run_backdate_vectors_match_committed() -> None:
    check_or_write(PATH, dump_cases(build()))


def test_the_range_always_passes_the_check() -> None:
    """§2.2's sufficiency: the bottom, middle and top of every range pass."""
    for case in build()["cases"]:
        for check in case["expected"]["checks"]:
            if "why" not in check:
                assert check["failure"] is None, (case["name"], check)


def test_below_the_floor_is_refused() -> None:
    for case in build()["cases"]:
        for check in case["expected"]["checks"]:
            if "why" in check:
                expected = "not_offered" if not case["expected"]["offered"] else "range"
                assert check["failure"] == expected, (case["name"], check)


WHY: dict[str, list[tuple[str | None, int | None]]] = {
    # name -> per `below` instant: (the unbounded failure, the event number it names)
    "backdate-plain": [("not_applied", None)],
    "backdate-with-skip": [("effect_changed", 1)],
    "backdate-pause-after-pauses": [("effect_changed", 1), ("not_applied", None)],
    "backdate-void-stale-lap": [("effect_changed", 2)],
    "backdate-void-already-paused": [("effect_changed", 4)],
    "backdate-void-resume-in-floor": [("effect_changed", 3)],
    "backdate-remove-lap-ghost": [("not_applied", None), (None, None)],
    "backdate-reopen-gap-pause": [("not_applied", None)],
    "backdate-pause-open-across-stop-reopen": [("not_applied", None)],
    "backdate-future-stale-lap-empty": [(None, None)],  # seg 5 stays stale: the accepted conservatism
    "backdate-applied-future-lap-empty": [("not_applied", None)],
    "backdate-past-seven-days": [("not_applied", None)],
    "backdate-alert-floor": [(None, None)],
}


def test_why_each_floor_term_is_there() -> None:
    """The documented reasons (§2.2 "Why each term is there"). A `None` failure is a time the
    floor excludes although the check would allow it: the accepted conservatism (a removed
    lap's whole ghost window, a gap, an alert that fired)."""
    built = {c["name"]: c for c in build()["cases"]}
    for name, whys in WHY.items():
        got = [c["why"] for c in built[name]["expected"]["checks"] if "why" in c]
        want = [{"failure": f, "event_id": None if n is None else eid(n)} for f, n in whys]
        assert got == want, name


def test_named_cases() -> None:
    built = {c["name"]: c["expected"] for c in build()["cases"]}
    assert built["backdate-plain"]["floor"] == at(60)
    assert built["backdate-plain"]["seg"] == 1
    assert built["backdate-lap-ignores-pauses"]["floor"] == at(0)
    assert built["backdate-pause-after-pauses"]["floor"] == at(40)
    assert built["backdate-remove-lap-ghost"]["floor"] == at(100)
    assert built["backdate-remove-pause-not-in-floor"]["floor"] == at(0)
    assert built["backdate-reopen-gap-lap"]["floor"] == at(60)
    assert built["backdate-void-future-event-ignored"]["floor"] == at(60)
    for empty in (
        "backdate-future-stale-lap-empty",
        "backdate-applied-future-lap-empty",
        "backdate-past-seven-days-empty",
    ):
        assert built[empty]["range"] is None, empty
    assert built["backdate-past-seven-days"]["range"] == [at(WEEK - 10 + 0.001), at(WEEK)]
    for off in (
        "backdate-paused-pause-not-offered",
        "backdate-stopped-not-offered",
        "backdate-next-not-offered-on-lap",
    ):
        assert not built[off]["offered"], off
        assert built[off]["range"] is None, off
    assert built["backdate-paused-lap-allowed"]["offered"]
    assert built["backdate-alert-floor"]["floor"] == at(50)


def test_lap_move_spec_names_the_cases() -> None:
    """lap-move.md §5.1 names some cases; every one it names with the `backdate-` prefix exists."""
    spec = (FIXTURES_DIR.parents[1] / "docs" / "specs" / "lap-move.md").read_text()
    named = set(re.findall(r"`(backdate-[a-z0-9-]+)`", spec))
    assert named, "the spec names no backdate vectors"
    assert named <= set(CASES), sorted(named - set(CASES))


# --- the sufficiency property over random runs ---------------------------------------------


def random_run(rng: random.Random) -> tuple[str, list[run_fold.Event], int]:
    """A random local view: taps with plausible and implausible segs, pauses, resumes, skips,
    removes and a stop-reopen, in a shuffled arrival order for the taps."""
    timer = rng.choice(["none", "three", "tiktok"])
    steps = [s["key"] for s in TIMER_SETS[timer]["steps"]]
    events: list[run_fold.Event] = [to_event(START)]
    t = 0
    pauses: list[str] = []
    n = 0
    for _ in range(rng.randint(0, 9)):
        t += rng.randint(1, 40) * 1000
        n += 1
        kind = rng.choice(["lap", "lap", "next", "skip", "pause", "resume", "remove", "stopreopen"])
        e_id = eid(n)
        base = run_fold.parse_instant(at(0))
        if kind in ("lap", "next"):
            events.append(
                run_fold.Event(e_id, "lap" if kind == "lap" else "next", base + t, seg=rng.randint(0, 3))
            )
        elif kind == "skip" and steps:
            events.append(
                run_fold.Event(e_id, "skip", base + t, seg=rng.randint(0, 3), step=rng.choice(steps))
            )
        elif kind == "pause":
            events.append(run_fold.Event(e_id, "pause", base + t))
            pauses.append(e_id)
        elif kind == "resume" and pauses:
            events.append(run_fold.Event(e_id, "resume", base + t, pause_id=rng.choice(pauses)))
        elif kind == "remove" and len(events) > 1:
            target = rng.choice(events[1:])
            events.append(run_fold.Event(e_id, "remove", base + t, target=target.id))
        elif kind == "stopreopen":
            events.append(run_fold.Event(e_id, "stop", base + t))
            t += rng.randint(1, 20) * 1000
            n += 1
            events.append(run_fold.Event(eid(n), "reopen", base + t, target=e_id))
    taps = [e for e in events[1:] if e.type in ("lap", "next", "skip", "pause", "resume")]
    rng.shuffle(taps)
    edits = [e for e in events[1:] if e not in taps]
    now = run_fold.parse_instant(at(0)) + t + rng.randint(1, 60) * 1000
    return timer, [events[0], *edits, *taps], now


@pytest.mark.parametrize("seed", range(4))
def test_random_runs_range_passes(seed: int) -> None:
    rng = random.Random(seed)
    checked = 0
    for _ in range(300):
        timer, events, now = random_run(rng)
        state = run_fold.fold(RUN, timer_of(timer), events)
        for kind in ("lap", "next", "pause"):
            bounds = run_backdate.backdate_range(kind, state, events, now)
            if bounds is None:
                continue
            lo, hi = bounds
            for t in {lo, (lo + hi) // 2, hi, rng.randint(lo, hi)}:
                tap = run_backdate.candidate(kind, TAP, t, state)
                result = run_backdate.check_backdate(RUN, timer_of(timer), events, tap, now)
                assert result.ok, (seed, kind, t, result, events)
                checked += 1
    assert checked > 200
