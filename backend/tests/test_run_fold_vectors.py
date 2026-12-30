"""Run fold vectors: ``shared/fixtures/run-fold-vectors.json``.

Generated from ``app/services/run_fold.py``: a run's events in arrival order, folded over its
version's timer into its state and (when stopped) its timing (docs/specs/timers.md §4, §2.3,
as changed by timers2.md §3: fold v4, lap-move.md §3.3: fold v5, and run-epic.md §1: fold v6).
``cases`` are the cases fold v5 and fold v6 agree on; ``cases_v6`` need fold v6 (a client port
still at v5 folds ``cases`` only, until it is ported: run-epic.md §4.3). The PWA
(``runFold.vectors.test.ts``) and the iOS app
(QuickrCore ``RunFoldVectorTests``) fold the same events with their ports and must reach the
same state, effects and timing (spec test R1); the backend runs them through the real
endpoint (T1, timers2.md T18). ``QUICKR_UPDATE_VECTORS=1`` (``make vectors``) rewrites the
file; otherwise the committed file must match.

The case list of timers2.md §12.1 is read from the spec (``tests/spec_cases.py``) by
:func:`test_vectors_cover_timers2`.
"""

from __future__ import annotations

import re
from typing import Any

from app.schemas.questions import Timer as Timer_v2
from app.services import run_fold
from app.services.run_fold import Event, Frozen, FrozenReason, LapType, Step, Timer
from tests.spec_cases import run_fold_v4_cases
from tests.vectors import FIXTURES_DIR, check_or_write, dump_cases

PATH = FIXTURES_DIR / "run-fold-vectors.json"
GENERATOR_VERSION = 6

RUN = "0a000000-0000-4000-8000-000000000000"
T0 = run_fold.parse_instant("2026-10-23T08:00:00Z")

# timers2.md §3.1: the timers the cases run on, as sent. ``TIMER_SETS`` is each one's normalised
# ``Timer`` v2 output (every list present, ``at_ms`` filled), what a topic version serves; the fold
# reads its steps and lap types.
TIMERS_IN: dict[str, dict[str, list[dict[str, str]]]] = {
    "none": {"steps": [], "laps": []},
    "two": {
        "steps": [{"key": "shower", "label": "Shower"}, {"key": "breakfast", "label": "Breakfast"}],
        "laps": [],
    },
    "three": {
        "steps": [
            {"key": "shower", "label": "Shower"},
            {"key": "breakfast", "label": "Breakfast"},
            {"key": "dress", "label": "Get dressed"},
        ],
        "laps": [],
    },
    "renamed": {"steps": [], "laps": [{"key": "cig", "label": "Cig"}]},
    "tiktok": {"steps": [], "laps": [{"key": "run", "label": "Run"}, {"key": "rest", "label": "Rest"}]},
    "three_types": {
        "steps": [{"key": "warmup", "label": "Warmup"}],
        "laps": [
            {"key": "run", "label": "Run"},
            {"key": "rest", "label": "Rest"},
            {"key": "walk", "label": "Walk"},
        ],
    },
    # run-epic.md: the owner's Smoke timer, four lap types and no steps.
    "smoke": {
        "steps": [],
        "laps": [
            {"key": "inhale", "label": "Inhale"},
            {"key": "hold", "label": "Hold"},
            {"key": "exhale", "label": "Exhale"},
            {"key": "rest", "label": "Rest"},
        ],
    },
}


def normalised(timer: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = Timer_v2.model_validate(timer).model_dump(mode="json")
    return out


TIMER_SETS: dict[str, dict[str, Any]] = {name: normalised(t) for name, t in TIMERS_IN.items()}


def eid(n: int) -> str:
    return f"0e000000-0000-4000-8000-{n:012d}"


def at(seconds: float | str) -> str:
    """``T0 + seconds`` as a wire string; a string is taken as given."""
    if isinstance(seconds, str):
        return seconds
    return run_fold.format_instant(T0 + round(seconds * 1000))


def ev(
    n: int | str,
    type_: str,
    seconds: float | str,
    seg: int | None = None,
    step: str | None = None,
    pause: int | str | None = None,
    target: int | str | None = None,
    to: float | str | None = None,
    **v6: Any,
) -> dict[str, Any]:
    """An event as the vectors carry it. ``n`` 0 is the run's start; a string is the id.
    ``target`` (reopen, remove, move, exclude) is an event number or an id; ``to`` (move) is
    seconds like ``at``. ``v6`` is fold v6's fields (run-epic.md §1.1: ``lap_type``, ``label``,
    ``kind``, ``excluded``, ``gap``, ``auto``): a key is present only on an event that sets it, so
    the events of the v5 cases are as they were."""
    assert set(v6) <= {"lap_type", "label", "kind", "excluded", "gap", "auto"}, v6
    pause_id = eid(pause) if isinstance(pause, int) else pause
    return v6 | {
        "id": n if isinstance(n, str) else RUN if n == 0 else eid(n),
        "type": type_,
        "at": at(seconds),
        "seg": seg,
        "step": step,
        "pause_id": pause_id,
        "target": eid(target) if isinstance(target, int) else target,
        "to": None if to is None else at(to),
    }


START = ev(0, "start", 0)
DAY = 24 * 60 * 60
# Two ids whose order differs between raw and lowercase comparison ("B" < "a" < "b").
UPPER_B = "0e000000-0000-4000-8000-00000000000B"
LOWER_A = "0e000000-0000-4000-8000-00000000000a"
# A pause whose id is uppercase, named in lowercase by a resume whose id sorts before it.
UPPER_PAUSE = "0e000000-0000-4000-8000-00000000000D"
LOWER_RESUME = "0e000000-0000-4000-8000-00000000000c"

# name -> (timer set, events in arrival order, frozen as (after, reason) or None)
CASES: dict[str, tuple[str, list[dict[str, Any]], tuple[int, FrozenReason] | None]] = {
    "sub-millisecond-instants-truncated": (
        "none",
        [
            ev(0, "start", "2026-10-23T08:00:00.000999Z"),
            ev(1, "lap", "2026-10-23T08:00:01.001999+00:00", seg=0),
            ev(2, "pause", "2026-10-23T09:00:01.500500+01:00"),
            ev(3, "resume", "2026-10-23T08:00:01.700999Z", pause=2),
            ev(4, "stop", "2026-10-23T03:00:02.002999-05:00"),
        ],
        None,
    ),
    "no-steps-start-stop": ("none", [START, ev(1, "stop", 442)], None),
    "no-steps-open": ("none", [START], None),
    "laps": ("none", [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 130, seg=1), ev(3, "stop", 200)], None),
    "three-steps-all-done": (
        "three",
        [START, ev(1, "next", 252, seg=0), ev(2, "next", 900, seg=1), ev(3, "stop", 1200)],
        None,
    ),
    "three-steps-open-on-second": ("three", [START, ev(1, "next", 252, seg=0)], None),
    "lap-between-steps": (
        "two",
        [START, ev(1, "lap", 100, seg=0), ev(2, "next", 150, seg=1), ev(3, "stop", 400)],
        None,
    ),
    "next-after-last-step": (
        "two",
        [
            START,
            ev(1, "next", 100, seg=0),
            ev(2, "next", 200, seg=1),
            ev(3, "next", 260, seg=2),
            ev(4, "stop", 300),
        ],
        None,
    ),
    "skip-on-a-step": (
        "three",
        [START, ev(1, "skip", 30, seg=0, step="shower"), ev(2, "next", 400, seg=0), ev(3, "stop", 700)],
        None,
    ),
    "skip-last-step-relabels-to-lap": (
        "two",
        [START, ev(1, "next", 100, seg=0), ev(2, "skip", 120, seg=1, step="breakfast")],
        None,
    ),
    "skip-from-a-lap": (
        "three",
        [
            START,
            ev(1, "lap", 50, seg=0),
            ev(2, "skip", 60, seg=1, step="breakfast"),
            ev(3, "next", 90, seg=1),
            ev(4, "stop", 300),
        ],
        None,
    ),
    "skip-from-a-lap-wrong-step-stale": (
        "three",
        [START, ev(1, "lap", 50, seg=0), ev(2, "skip", 60, seg=1, step="dress")],
        None,
    ),
    "skip-from-a-lap-no-step": (
        "none",
        [START, ev(1, "skip", 60, seg=0, step="shower"), ev(2, "stop", 100)],
        None,
    ),
    "skip-stale-seg": (
        "three",
        [START, ev(1, "lap", 50, seg=0), ev(2, "lap", 60, seg=1), ev(3, "skip", 65, seg=1, step="breakfast")],
        None,
    ),
    "double-tapped-skip": (
        "three",
        [
            START,
            ev(1, "skip", 30, seg=0, step="shower"),
            ev(2, "skip", 31, seg=0, step="shower"),
            ev(3, "stop", 100),
        ],
        None,
    ),
    "resume-at-the-pause-instant": (
        "none",
        # The resume's id sorts before its pause's: it still applies after it.
        [START, ev(9, "pause", 60), ev(3, "resume", 60, pause=9), ev(4, "stop", 90)],
        None,
    ),
    "resume-at-the-pause-instant-mixed-case": (
        "none",
        # Ids compare lowercase: the resume names its pause in another case, and still sorts
        # right after it.
        [
            START,
            ev(UPPER_PAUSE, "pause", 60),
            ev(LOWER_RESUME, "resume", 60, pause=UPPER_PAUSE.lower()),
            ev(4, "stop", 90),
        ],
        None,
    ),
    "stopped-before-the-last-step": ("three", [START, ev(1, "next", 100, seg=0), ev(2, "stop", 200)], None),
    "pause-resume": (
        "none",
        [START, ev(1, "pause", 60), ev(2, "resume", 90, pause=1), ev(3, "stop", 120)],
        None,
    ),
    "paused-open-run": ("two", [START, ev(1, "next", 10, seg=0), ev(2, "pause", 20)], None),
    "double-pause-and-stray-resume": (
        "none",
        [
            START,
            ev(1, "resume", 5, pause=9),
            ev(2, "pause", 10),
            ev(3, "pause", 11),
            ev(4, "resume", 20, pause=2),
            ev(5, "stop", 30),
        ],
        None,
    ),
    "resume-naming-an-older-pause": (
        "none",
        [
            START,
            ev(1, "pause", 60),
            ev(2, "resume", 120, pause=1),
            ev(3, "pause", 180),
            ev(5, "resume", 300, pause=3),
            ev(4, "resume", 240, pause=1),  # offline, arrives last
            ev(6, "stop", 360),
        ],
        None,
    ),
    "next-while-paused": (
        "two",
        [
            START,
            ev(1, "pause", 60),
            ev(2, "next", 90, seg=0),
            ev(3, "resume", 150, pause=1),
            ev(4, "stop", 200),
        ],
        None,
    ),
    "next-while-paused-pause-open": (
        "two",
        # The closed segment's paused_ms runs from the open pause to the segment's end.
        [START, ev(1, "pause", 60), ev(2, "next", 90, seg=0)],
        None,
    ),
    "stop-while-paused": (
        "two",
        [START, ev(1, "next", 30, seg=0), ev(2, "pause", 60), ev(3, "stop", 100)],
        None,
    ),
    "double-next-two-devices": (
        "three",
        [START, ev(2, "next", 101, seg=0), ev(1, "next", 100, seg=0), ev(3, "stop", 200)],
        None,
    ),
    "stale-seg": ("three", [START, ev(1, "next", 100, seg=1), ev(2, "lap", 110, seg=4)], None),
    "offline-taps-after-stop": (
        "three",
        [START, ev(1, "stop", 600), ev(2, "next", 200, seg=0), ev(3, "lap", 700, seg=1)],
        None,
    ),
    "late-merge-turns-next-stale": (
        "three",
        [START, ev(1, "next", 300, seg=0), ev(2, "stop", 600), ev(3, "next", 240, seg=0)],
        None,
    ),
    "edited-run-late-taps": (
        "three",
        [START, ev(1, "next", 300, seg=0), ev(2, "stop", 600), ev(3, "next", 240, seg=0), ev(4, "stop", 610)],
        (3, "run_edited"),
    ),
    "entry-deleted-late-taps": (
        "two",
        [START, ev(1, "stop", 600), ev(2, "next", 240, seg=0)],
        (2, "entry_deleted"),
    ),
    "discarded-late-taps": (
        "two",
        [START, ev(1, "next", 100, seg=0), ev(2, "discard", 200), ev(3, "lap", 150, seg=1)],
        (3, "already_closed"),
    ),
    "two-stops": ("none", [START, ev(1, "stop", 100), ev(2, "stop", 90)], None),
    "discard-then-stop": (
        "two",
        [START, ev(1, "next", 50, seg=0), ev(2, "discard", 100), ev(3, "stop", 120)],
        None,
    ),
    "next-at-the-start-instant": (
        "two",
        [START, ev(1, "next", 0, seg=0), ev(2, "stop", 50)],
        None,
    ),
    "uppercase-run-id": (
        "two",
        [
            {**START, "id": RUN.upper()},
            ev(1, "next", 30, seg=0),
            ev(RUN.upper(), "start", 0),
            ev(2, "stop", 60),
        ],
        None,
    ),
    "stop-at-a-next-instant": ("two", [START, ev(1, "next", 100, seg=0), ev(2, "stop", 100)], None),
    "equal-at-tie-break-by-id": (
        "three",
        [START, ev(UPPER_B, "next", 100, seg=0), ev(LOWER_A, "next", 100, seg=0), ev(3, "stop", 200)],
        None,
    ),
    "events-before-start": (
        "two",
        [START, ev(1, "next", -5, seg=0), ev(2, "pause", -1), ev(3, "stop", 50)],
        None,
    ),
    "client-stop-before-start": (
        "none",
        [START, ev(1, "stop", -10), ev(2, "stop", 20), ev(3, "stop", -5)],
        None,
    ),
    "too-long": (
        "none",
        [
            START,
            ev(1, "lap", 7 * DAY, seg=0),
            ev(2, "lap", 7 * DAY + 0.001, seg=1),
            ev(3, "stop", 7 * DAY + 1),
        ],
        None,
    ),
    "merged-start": ("two", [START, ev(1, "start", -60), ev(2, "next", 30, seg=0)], None),
    "replayed-event": (
        "two",
        [START, ev(1, "next", 30, seg=0), ev(1, "next", 30, seg=0), ev(0, "start", 0), ev(2, "stop", 60)],
        None,
    ),
    "finish-has-no-effect": ("none", [START, ev(1, "stop", 60), ev(2, "finish", 70)], None),
    # After a valid stop, after_stop is checked before too_long (the lap is within the server's
    # `now + 24 h` bound in test_api_runs.py's T1 run).
    "after-stop-beyond-the-limit": (
        "none",
        [START, ev(1, "stop", 100), ev(2, "lap", 7 * DAY + 3600, seg=0)],
        None,
    ),
    # The open pause covers the whole second segment: its overlap is clamped to the segment's start.
    "next-twice-while-paused-open": (
        "three",
        [START, ev(1, "pause", 30), ev(2, "next", 60, seg=0), ev(3, "next", 100, seg=1)],
        None,
    ),
    # A discard drops the open pause: no paused_since, and no open-pause overlap in the segments.
    "pause-then-discard": (
        "two",
        [START, ev(1, "pause", 10), ev(2, "next", 20, seg=0), ev(3, "discard", 60)],
        None,
    ),
    "resume-uppercase-pause-id": (
        "two",
        [START, ev(1, "pause", 30), ev(2, "resume", 60, pause=eid(1).upper()), ev(3, "stop", 100)],
        None,
    ),
    # The same id in another case is a replay, not a second event (the server answers a replay
    # with other content 409, so the content is the same).
    "replayed-event-id-case": (
        "two",
        [START, ev(1, "next", 30, seg=0), ev(eid(1).upper(), "next", 30, seg=0), ev(2, "stop", 60)],
        None,
    ),
}


# Fold v4 (timers2.md §12.1): lap types, reopen, remove. Times in seconds from T0.
CASES |= {
    # §3.2 lap labelling
    "renamed-laps": (
        "renamed",
        [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 130, seg=1), ev(3, "stop", 200)],
        None,
    ),
    "tiktok-cycle": (
        "tiktok",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 120, seg=1),
            ev(3, "lap", 180, seg=2),
            ev(4, "lap", 240, seg=3),
            ev(5, "stop", 300),
        ],
        None,
    ),
    "three-types-with-step": (
        "three_types",
        [
            START,
            ev(1, "next", 60, seg=0),
            ev(2, "lap", 120, seg=1),
            ev(3, "lap", 180, seg=2),
            ev(4, "lap", 240, seg=3),
            ev(5, "lap", 270, seg=4),
            ev(6, "stop", 300),
        ],
        None,
    ),
    # §3.4 reopen
    "reopen-accidental-stop": (  # §6.1
        "none",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "stop", 90),
            ev(10, "finish", 95),
            ev(3, "reopen", 110, target=2),
            ev(4, "lap", 150, seg=1),
            ev(5, "stop", 180),
        ],
        None,
    ),
    "reopen-then-restop-labels": (
        "renamed",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "stop", 90),
            ev(3, "reopen", 110, target=2),
            ev(4, "lap", 150, seg=1),
            ev(5, "stop", 180),
        ],
        None,
    ),
    "reopen-not-terminal": (
        "none",
        [START, ev(1, "stop", 60), ev(2, "stop", 70), ev(3, "reopen", 80, target=2)],
        None,
    ),
    "reopen-unknown-target": ("none", [START, ev(1, "stop", 60), ev(2, "reopen", 80, target=99)], None),
    "reopen-after-discard": (
        "none",
        [START, ev(1, "discard", 60), ev(2, "stop", 70), ev(3, "reopen", 80, target=2)],
        None,
    ),
    "reopen-stale-at": ("none", [START, ev(1, "stop", 60), ev(2, "reopen", 60, target=1)], None),
    "reopen-too-long": (
        "none",
        [START, ev(1, "stop", 7 * DAY - 10), ev(2, "reopen", 7 * DAY + 0.001, target=1)],
        None,
    ),
    "reopen-double-tap": (
        "none",
        [START, ev(1, "stop", 60), ev(2, "reopen", 80, target=1), ev(3, "reopen", 80.3, target=1)],
        None,
    ),
    "reopen-revert-by-discard": (  # §6.2
        "none",
        [
            START,
            ev(1, "stop", 90),
            ev(2, "reopen", 110, target=1),
            ev(3, "lap", 130, seg=0),
            ev(4, "discard", 150),
        ],
        None,
    ),
    "reopen-revert-then-reopen-again": (
        "none",
        [
            START,
            ev(1, "stop", 90),
            ev(2, "reopen", 110, target=1),
            ev(3, "discard", 150),
            ev(4, "reopen", 160, target=1),
            ev(5, "lap", 170, seg=0),
        ],
        None,
    ),
    "reopen-second-stop-new-terminal": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 80, target=1),
            ev(3, "lap", 100, seg=0),
            ev(4, "stop", 120),
        ],
        None,
    ),
    "stop-reopen-stop-reopen-discard-discard": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 70, target=1),
            ev(3, "stop", 90),
            ev(4, "reopen", 100, target=3),
            ev(5, "discard", 110),  # reverts reopen 4: stop 3 is the terminal again
            ev(6, "discard", 120),  # already_closed, never a revert of reopen 2
        ],
        None,
    ),
    "stop-reopen-remove-gap-revert-reopen-remove-gap-revert": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 70, target=1),
            ev(3, "remove", 75, target=1),
            ev(4, "discard", 80),  # revert: stop 1 applied again, remove 3 no_target
            ev(5, "reopen", 90, target=1),
            ev(6, "remove", 95, target=1),  # eligible again: effects are recomputed from scratch
            ev(7, "discard", 100),  # revert: remove 6 no_target in turn
        ],
        None,
    ),
    "reopen-offline-stop-earlier-than-reopen": (
        "none",
        [
            START,
            ev(1, "stop", 10),
            ev(2, "reopen", 30, target=1),
            ev(3, "lap", 35, seg=0),
            ev(4, "stop", 20),  # another device's offline stop: the new terminal
        ],
        None,
    ),
    "reopen-while-paused-ends-pause": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "stop", 60),
            ev(3, "reopen", 90, target=2),
            ev(4, "resume", 100, pause=1),  # the reopen ended the pause: not_paused
            ev(5, "stop", 120),
        ],
        None,
    ),
    "reopen-gap-removed-user-pause-inside-gap": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 90, target=1),
            ev(3, "remove", 95, target=1),
            ev(4, "pause", 70),  # offline, inside the (removed) gap
            ev(5, "resume", 100, pause=4),  # the reopen ended it: not_paused
            ev(6, "stop", 120),
        ],
        None,
    ),
    "resume-inside-gap-stale": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "stop", 60),
            ev(3, "reopen", 90, target=2),
            ev(4, "resume", 70, pause=1),  # offline, inside the gap: the gap owns the pause
            ev(5, "stop", 120),
        ],
        None,
    ),
    "gap-pause-equal-time-user-resume": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "stop", 60),
            ev(3, "reopen", 90, target=2),
            ev(4, "resume", 60, pause=1),  # at the stop's instant: the gap pause sorts first
            ev(5, "stop", 120),
        ],
        None,
    ),
    "gap-resume-equal-time-user-pause": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 90, target=1),
            ev(3, "pause", 90),  # at the reopen's instant: the gap still owns the pause
            ev(4, "stop", 120),
        ],
        None,
    ),
    "two-gap-pauses-equal-time": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 80, target=1),
            ev(3, "stop", 60),  # an offline stop at the same instant: the new terminal
            ev(4, "reopen", 100, target=3),
            ev(5, "stop", 120),
        ],
        None,
    ),
    "reopen-lap-inside-gap": (  # §6.6
        "none",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "stop", 120),
            ev(3, "lap", 130, seg=1),  # device B, offline
            ev(4, "reopen", 150, target=2),
            ev(5, "stop", 180),
        ],
        None,
    ),
    # §3.4 remove
    "remove-pause": (  # §6.3 (a)
        "none",
        [
            START,
            ev(1, "pause", 60),
            ev(2, "resume", 80, pause=1),
            ev(3, "lap", 120, seg=0),
            ev(4, "remove", 130, target=1),
        ],
        None,
    ),
    "remove-pause-resume-deleted": (
        "none",
        [
            START,
            ev(1, "pause", 60),
            ev(2, "remove", 70, target=1),
            ev(3, "resume", 80, pause=1),
            ev(4, "stop", 100),
        ],
        None,
    ),
    "remove-void-pause-noop": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "pause", 40),  # already_paused
            ev(3, "resume", 50, pause=2),  # stale before the remove, deleted after it
            ev(4, "resume", 60, pause=1),
            ev(5, "remove", 70, target=2),
            ev(6, "stop", 100),
        ],
        None,
    ),
    "remove-pause-changes-which-pause-applies": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "pause", 40),  # already_paused under pause 1, applied once it is removed
            ev(3, "resume", 60, pause=2),
            ev(4, "remove", 70, target=1),
            ev(5, "stop", 100),
        ],
        None,
    ),
    "remove-gap-pause": (  # §6.3 (b)
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 90, target=1),
            ev(3, "remove", 100, target=1),
            ev(4, "stop", 120),
        ],
        None,
    ),
    "remove-lap-merges-previous": (
        "none",
        [START, ev(1, "lap", 60, seg=0), ev(2, "remove", 90, target=1), ev(3, "stop", 120)],
        None,
    ),
    "remove-lap-renumbers-types": (  # §6.4
        "tiktok",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 60.4, seg=1),
            ev(3, "lap", 120, seg=2),
            ev(4, "remove", 125, target=2),
            ev(5, "lap", 150, seg=2),
        ],
        None,
    ),
    "remove-lap-ghost-keeps-later-lap-applied": (
        "none",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 120, seg=1),  # its device saw lap 1: still applied after the remove
            ev(3, "remove", 130, target=1),
            ev(4, "lap", 150, seg=1),  # after the remove: the renumbered seg
            ev(5, "stop", 180),
        ],
        None,
    ),
    "remove-two-laps-ghosts-stack": (
        "none",
        [
            START,
            ev(1, "lap", 30, seg=0),
            ev(2, "lap", 60, seg=1),
            ev(3, "lap", 90, seg=2),
            ev(4, "remove", 100, target=1),
            ev(5, "remove", 101, target=2),
            ev(6, "stop", 120),
        ],
        None,
    ),
    "remove-stale-lap-no-ghost": (
        "none",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 61, seg=0),  # a stale double tap
            ev(3, "remove", 70, target=2),
            ev(4, "lap", 90, seg=1),
            ev(5, "stop", 120),
        ],
        None,
    ),
    "remove-lap-after-stop-late-merge": (  # §6.5
        "renamed",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 65, seg=1),
            ev(3, "stop", 180),
            ev(4, "remove", 220, target=1),
        ],
        None,
    ),
    "remove-lap-after-stop-then-late-lap": (  # §6.5, the late lap from another device
        "renamed",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 65, seg=1),
            ev(3, "stop", 180),
            ev(4, "remove", 220, target=1),
            ev(5, "lap", 120, seg=2),
        ],
        None,
    ),
    "remove-years-later-applies": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "resume", 40, pause=1),
            ev(3, "stop", 60),
            ev(4, "remove", 400 * DAY, target=1),
        ],
        None,
    ),
    "remove-next-is-no-target": (
        "two",
        [START, ev(1, "next", 60, seg=0), ev(2, "remove", 70, target=1)],
        None,
    ),
    "remove-terminal-stop-no-target": (
        "none",
        [START, ev(1, "stop", 60), ev(2, "remove", 70, target=1)],
        None,
    ),
    "remove-twice-no-target": (
        "none",
        [START, ev(1, "pause", 30), ev(2, "remove", 40, target=1), ev(3, "remove", 41, target=1)],
        None,
    ),
    "remove-at-before-target-no-target": (
        "none",
        [START, ev(1, "pause", 30), ev(2, "remove", 30, target=1), ev(3, "remove", 29, target=1)],
        None,
    ),
    "remove-then-revert-restores-stop": (  # §6.3 (b), the discard instead
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 90, target=1),
            ev(3, "remove", 100, target=1),
            ev(4, "discard", 110),
        ],
        None,
    ),
    # §3.3 event ids
    "timing-carries-event-ids": (
        "three_types",
        [
            START,
            ev(1, "next", 30, seg=0),
            ev(2, "pause", 40),
            ev(3, "resume", 50, pause=2),
            ev(4, "lap", 70, seg=1),
            ev(5, "stop", 90),
            ev(6, "reopen", 100, target=5),
            ev(7, "stop", 120),
        ],
        None,
    ),
    # §3.6 late merges: the server's cut-off
    "frozen-reopen-run-edited": (
        "none",
        [START, ev(1, "stop", 60), ev(2, "reopen", 80, target=1)],
        (2, "run_edited"),
    ),
    "frozen-remove-entry-deleted": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "resume", 40, pause=1),
            ev(3, "stop", 60),
            ev(4, "remove", 80, target=1),
        ],
        (4, "entry_deleted"),
    ),
}


# lap-move.md §5.1, Phase A: backdated taps ("Lap earlier…"). Fold v4 unchanged: a backdated tap is an
# ordinary event with an earlier `at`, often arriving after events with later instants.
CASES |= {
    "lap-backdated-applies": (
        "none",
        [START, ev(1, "pause", 10), ev(2, "resume", 20, pause=1), ev(3, "lap", 70, seg=0)],
        None,
    ),
    "lap-backdated-typed": (
        "tiktok",
        [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 120, seg=1), ev(3, "lap", 150, seg=2)],
        None,
    ),
    "lap-backdated-crosses-pause": (
        "none",
        [START, ev(1, "pause", 30), ev(2, "resume", 60, pause=1), ev(3, "lap", 45, seg=0)],
        None,
    ),
    "lap-backdated-below-floor-skip-stale": (
        "three",
        [START, ev(1, "skip", 30, seg=0, step="shower"), ev(2, "next", 20, seg=0)],
        None,
    ),
    "lap-backdated-in-ghost-window-stale": (
        "none",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "lap", 90, seg=1),
            ev(3, "remove", 100, target=2),
            ev(4, "lap", 95, seg=1),
        ],
        None,
    ),
    "lap-backdated-two-devices": ("none", [START, ev(2, "lap", 80, seg=0), ev(1, "lap", 60, seg=0)], None),
    "lap-backdated-two-devices-backdated-first": (
        "none",
        [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 80, seg=0)],
        None,
    ),
    "next-backdated-remote-skip-stale": (
        "three",
        [START, ev(2, "skip", 80, seg=0, step="shower"), ev(1, "next", 60, seg=0)],
        None,
    ),
    "pause-backdated-spans-lap": ("none", [START, ev(1, "lap", 60, seg=0), ev(2, "pause", 40)], None),
    "pause-backdated-unseen-resume-stale": (
        "none",
        [START, ev(2, "pause", 50), ev(3, "resume", 70, pause=2), ev(1, "pause", 40)],
        None,
    ),
    "next-backdated": ("two", [START, ev(1, "next", 30, seg=0)], None),
    "backdated-then-queued-lap": ("none", [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 100, seg=1)], None),
    "backdated-then-queued-lap-reversed": (
        "none",
        [START, ev(2, "lap", 100, seg=1), ev(1, "lap", 60, seg=0)],
        None,
    ),
}


def mv(n: int, target: int | str, seconds: float, to: float) -> dict[str, Any]:
    """A move (lap-move.md §3): ``target`` an event number or id, ``seconds`` its own stamp."""
    return ev(n, "move", seconds, target=target, to=to)


# lap-move.md §5.1, Phase B: `move(target, to)`, fold v5 (§3.3). Instants in seconds from T0.
# Gap-wall shapes reused below: lap 60, stop 100, reopen 150, lap 180, stop 200 (gap [100, 150]).
_GAP = [
    START,
    ev(1, "lap", 60, seg=0),
    ev(2, "stop", 100),
    ev(3, "reopen", 150, target=2),
    ev(4, "lap", 180, seg=1),
    ev(5, "stop", 200),
]
_TWO_LAPS = [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 120, seg=1)]
_PAUSE_LAP_STOP = [
    START,
    ev(1, "pause", 30),
    ev(2, "resume", 60, pause=1),
    ev(3, "lap", 90, seg=0),
    ev(4, "stop", 120),
]
PHASE_B: dict[str, tuple[str, list[dict[str, Any]], tuple[int, FrozenReason] | None]] = {
    # Windows and basics
    "move-lap-earlier": ("none", [*_TWO_LAPS, mv(3, 1, 130, 45)], None),
    "move-lap-later": ("none", [*_TWO_LAPS, mv(3, 1, 130, 90)], None),
    "move-lap-out-of-range-before-previous": ("none", [*_TWO_LAPS, mv(3, 2, 130, 50)], None),
    "move-lap-out-of-range-after-next": ("none", [*_TWO_LAPS, mv(3, 1, 130, 125)], None),
    # Live: `to` may equal the move's own `at` ("now"), never pass it.
    "move-lap-beyond-own-at": (
        "none",
        [START, ev(1, "lap", 60, seg=0), mv(2, 1, 100, 110), mv(3, 1, 100, 100)],
        None,
    ),
    "move-lap-equal-to-neighbour-out-of-range": (
        "none",
        [*_TWO_LAPS, mv(3, 1, 130, 120), mv(4, 2, 130, 60), mv(5, 1, 130, 0)],
        None,
    ),
    "move-open-segment-start": ("none", [START, ev(1, "lap", 60, seg=0), mv(2, 1, 90, 50)], None),
    "move-next-step-boundary": (
        "two",
        [START, ev(1, "next", 100, seg=0), ev(2, "next", 200, seg=1), ev(3, "stop", 300), mv(4, 1, 400, 80)],
        None,
    ),
    "move-pause-start": ("none", [*_PAUSE_LAP_STOP, mv(5, 1, 200, 20)], None),
    "move-pause-end": ("none", [*_PAUSE_LAP_STOP, mv(5, 2, 200, 70)], None),
    "move-open-pause-start": (
        "none",
        [START, ev(1, "lap", 60, seg=0), ev(2, "pause", 80), mv(3, 2, 100, 50)],
        None,
    ),
    "move-lap-across-pause": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "resume", 50, pause=1),
            ev(3, "lap", 60, seg=0),
            ev(4, "stop", 120),
            mv(5, 3, 200, 40),
        ],
        None,
    ),
    "move-closed-pause-across-open-segment-start": (
        "none",
        [START, ev(1, "pause", 30), ev(2, "resume", 50, pause=1), ev(3, "lap", 60, seg=0), mv(4, 2, 100, 70)],
        None,
    ),
    # Gaps and provenance
    "move-lap-into-gap-out-of-range": ("none", [*_GAP, mv(6, 1, 300, 120)], None),
    "move-lap-across-gap-out-of-range": ("none", [*_GAP, mv(6, 1, 300, 170), mv(7, 4, 300, 70)], None),
    "move-lap-inside-gap-stays-inside": (
        "none",
        [
            START,
            ev(1, "lap", 60, seg=0),
            ev(2, "stop", 100),
            ev(3, "lap", 120, seg=1),
            ev(4, "reopen", 150, target=2),
            ev(5, "stop", 200),
            mv(6, 3, 300, 160),
            mv(7, 3, 300, 90),
            mv(8, 3, 300, 140),
        ],
        None,
    ),
    "move-lap-at-gap-stop-edge-stays-inside": (
        "none",
        [
            START,
            ev(1, "stop", 100),
            ev(2, "lap", 100, seg=0),
            ev(3, "reopen", 150, target=1),
            ev(4, "stop", 200),
            mv(5, 2, 300, 90),
            mv(6, 2, 300, 120),
        ],
        None,
    ),
    "move-lap-at-gap-reopen-edge-stays-inside": (
        "none",
        [
            START,
            ev(1, "stop", 100),
            ev(2, "reopen", 150, target=1),
            ev(3, "lap", 150, seg=0),
            ev(4, "stop", 200),
            mv(5, 3, 300, 160),
            mv(6, 3, 300, 130),
        ],
        None,
    ),
    # Equal-time stops (timers2.md `two-gap-pauses-equal-time`): gaps [60, 80] and [60, 100] intersect.
    "move-lap-overlapping-gaps": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 80, target=1),
            ev(3, "stop", 60),
            ev(10, "lap", 70, seg=0),  # inside both gaps: its window is their intersection (60, 80)
            ev(4, "lap", 90, seg=1),  # inside [60, 100] only, after [60, 80]: (80, 100)
            ev(5, "reopen", 100, target=3),
            ev(6, "stop", 120),
            mv(7, 4, 200, 70),
            mv(8, 4, 200, 105),
            mv(9, 4, 200, 85),
            mv(11, 10, 200, 82),
            mv(12, 10, 200, 75),
        ],
        None,
    ),
    # Gaps [50, 100] and [100, 150] share the edge 100: a lap at 100 is in both and can't move.
    "move-lap-shared-gap-edge": (
        "none",
        [
            START,
            ev(5, "lap", 30, seg=0),
            ev(1, "stop", 50),
            ev(2, "reopen", 100, target=1),
            ev(3, "stop", 100),
            ev(4, "reopen", 150, target=3),
            ev(6, "lap", 100, seg=1),
            ev(7, "lap", 170, seg=2),
            ev(8, "stop", 200),
            mv(9, 7, 300, 120),
            mv(10, 6, 300, 90),
            mv(11, 6, 300, 110),
            mv(12, 5, 300, 40),
        ],
        None,
    ),
    "move-lap-across-removed-gap-applies": (
        "none",
        [*_GAP, ev(6, "remove", 250, target=2), mv(7, 1, 300, 170)],
        None,
    ),
    "move-pause-into-gap-out-of-range": (
        "none",
        [
            START,
            ev(1, "pause", 20),
            ev(2, "resume", 40, pause=1),
            ev(10, "pause", 80),  # the gap takes it over at 100: one pause [80, 150)
            ev(3, "stop", 100),
            ev(4, "reopen", 150, target=3),
            ev(5, "pause", 160),
            ev(6, "resume", 170, pause=5),
            ev(7, "stop", 200),
            mv(8, 2, 300, 120),
            mv(9, 5, 300, 130),
            mv(11, 10, 300, 110),  # only the wall stops it: the pause itself ends at 150
            mv(12, 10, 300, 90),
        ],
        None,
    ),
    # A user pause a gap took over: its start is movable up to S.at; its end (the gap's) isn't.
    "pause-open-across-stop-reopen": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "stop", 60),
            ev(3, "reopen", 90, target=2),
            ev(4, "resume", 100, pause=1),
            ev(5, "stop", 120),
            mv(6, 1, 200, 70),
            mv(7, 1, 200, 45),
            mv(8, 4, 200, 95),
            mv(9, 3, 200, 85),
        ],
        None,
    ),
    "move-gap-pause-start-no-target": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "pause", 70),
            ev(3, "reopen", 90, target=1),
            ev(4, "stop", 120),
            mv(5, 1, 200, 55),
            mv(6, 2, 200, 65),
        ],
        None,
    ),
    "move-gap-edge-no-target": (
        "none",
        [START, ev(1, "stop", 60), ev(2, "reopen", 90, target=1), ev(3, "stop", 120), mv(4, 2, 200, 95)],
        None,
    ),
    "move-user-pause-in-removed-gap": (
        "none",
        [
            START,
            ev(1, "stop", 60),
            ev(2, "reopen", 90, target=1),
            ev(3, "remove", 95, target=1),
            ev(4, "pause", 70),
            ev(5, "resume", 100, pause=4),
            ev(6, "stop", 120),
            mv(7, 4, 200, 65),
            mv(8, 5, 200, 95),
        ],
        None,
    ),
    "timing-pause-start-end-id": (
        "none",
        [
            START,
            ev(1, "pause", 10),
            ev(2, "resume", 20, pause=1),
            ev(3, "pause", 30),
            ev(4, "stop", 40),
            ev(5, "reopen", 60, target=4),
            ev(6, "stop", 70),
            ev(7, "reopen", 80, target=6),
            ev(8, "pause", 90),
            ev(9, "stop", 100),
        ],
        None,
    ),
    # Arrival and frozen
    "move-before-target-no-target": ("none", [START, mv(2, 1, 70, 50), ev(1, "lap", 60, seg=0)], None),
    "move-twice-in-order": ("none", [*_TWO_LAPS, mv(3, 1, 130, 50), mv(4, 1, 131, 70)], None),
    "move-second-judged-after-first": ("none", [*_TWO_LAPS, mv(3, 1, 130, 30), mv(4, 2, 131, 45)], None),
    "move-of-move-no-target": ("none", [*_TWO_LAPS, mv(3, 1, 130, 50), mv(4, 3, 131, 40)], None),
    "move-then-remove-deleted": (
        "none",
        [*_TWO_LAPS, mv(3, 1, 130, 50), ev(4, "remove", 140, target=1)],
        None,
    ),
    "remove-then-move-deleted": (
        "none",
        [*_TWO_LAPS, ev(3, "remove", 130, target=1), mv(4, 1, 140, 50)],
        None,
    ),
    "move-resume-of-removed-pause-deleted": (
        "none",
        [
            START,
            ev(1, "pause", 30),
            ev(2, "resume", 40, pause=1),
            ev(3, "stop", 60),
            ev(4, "remove", 70, target=1),
            mv(5, 2, 80, 45),
        ],
        None,
    ),
    "move-stale-lap-no-target": (
        "none",
        [START, ev(1, "lap", 60, seg=0), ev(2, "lap", 61, seg=0), mv(3, 2, 90, 70)],
        None,
    ),
    # lap-move.md's `move-start-no-target` and `move-stop-no-target` are gone: fold v6 makes the
    # start and the terminal stop move targets (run-epic.md §1.5; `move_start_later`, `move_stop`).
    # Another device's late lap at 80 (it saw the lap at 60) lands in the move's window.
    "move-then-late-tap-in-window-out-of-range": (
        "none",
        [START, ev(1, "lap", 60, seg=0), mv(2, 1, 100, 90), ev(3, "lap", 80, seg=1)],
        None,
    ),
    # Pass 2 runs on the original instants: the offline skip at 70 (seg 1, it saw the next at 60)
    # applies though the move puts the boundary at 80.
    "move-offline-tap-seg-unaffected": (
        "two",
        [START, ev(1, "next", 60, seg=0), mv(2, 1, 90, 80), ev(3, "skip", 70, seg=1, step="breakfast")],
        None,
    ),
    "move-on-stopped-run-late-merge": (
        "renamed",
        [*_TWO_LAPS, ev(3, "stop", 180), mv(4, 2, 300, 100)],
        None,
    ),
    "frozen-move-run-edited": (
        "none",
        [START, ev(1, "lap", 60, seg=0), ev(2, "stop", 120), mv(3, 1, 200, 50)],
        (3, "run_edited"),
    ),
    "frozen-move-entry-deleted": (
        "none",
        [START, ev(1, "lap", 60, seg=0), ev(2, "stop", 120), mv(3, 1, 200, 50)],
        (3, "entry_deleted"),
    ),
    "move-typed-laps-keep-labels": (
        "tiktok",
        [*_TWO_LAPS, ev(3, "lap", 180, seg=2), ev(4, "stop", 240), mv(5, 2, 300, 100)],
        None,
    ),
}
CASES |= PHASE_B


# --- fold v6 (docs/specs/run-epic.md §1.10) ---------------------------------------------------
# Instants in seconds from T0. `smoke` is Inhale, Hold, Exhale, Rest; `tiktok` Run, Rest.


def lap(n: int, seconds: float, seg: int, lap_type: str | None = None) -> dict[str, Any]:
    return (
        ev(n, "lap", seconds, seg=seg)
        if lap_type is None
        else ev(n, "lap", seconds, seg=seg, lap_type=lap_type)
    )


def mark(n: int, seconds: float, label: str | None = None, kind: str | None = None) -> dict[str, Any]:
    fields: dict[str, Any] = {k: v for k, v in (("label", label), ("kind", kind)) if v is not None}
    return ev(n, "mark", seconds, **fields)


def exclude(n: int, target: int | str, seconds: float, excluded: bool = True) -> dict[str, Any]:
    return ev(n, "exclude", seconds, target=target, excluded=excluded)


def auto_stop(n: int, seconds: float) -> dict[str, Any]:
    return ev(n, "stop", seconds, auto=True)


def carry_on(n: int, target: int, seconds: float) -> dict[str, Any]:
    return ev(n, "reopen", seconds, target=target, gap="active")


WEEK = 7 * DAY
# A lap at 60, an automatic stop at 360 (five minutes on the lap).
_STUCK = [START, lap(1, 60, 0, "hold"), auto_stop(2, 360)]

V6: dict[str, tuple[str, list[dict[str, Any]], tuple[int, FrozenReason] | None]] = {
    # §1.2: a lap names its type.
    "typed_lap_basic": (
        "smoke",
        [START, lap(1, 10, 0, "hold"), lap(2, 20, 1, "exhale"), ev(3, "stop", 30)],
        None,
    ),
    "typed_lap_skips_stage": (
        "smoke",
        [START, lap(1, 10, 0, "exhale"), lap(2, 20, 1, "rest"), lap(3, 30, 2, "inhale")],
        None,
    ),
    "typed_lap_unknown_key": ("smoke", [START, lap(1, 10, 0, "nope"), lap(2, 20, 1, "rest")], None),
    "untyped_equals_v5": (
        "smoke",
        [START, *(lap(n, 10 * n, n - 1) for n in range(1, 6)), ev(6, "stop", 60)],
        None,
    ),
    "typed_then_untyped_rotates": (
        "smoke",
        [START, lap(1, 10, 0, "rest"), lap(2, 20, 1), lap(3, 30, 2), lap(4, 40, 3, "inhale"), lap(5, 50, 4)],
        None,
    ),
    # Hold (1) is removed: Exhale and Rest keep their names, and the unnamed lap after them re-derives.
    "typed_remove_keeps_names": (
        "smoke",
        [
            START,
            lap(1, 10, 0, "hold"),
            lap(2, 20, 1, "exhale"),
            lap(3, 30, 2, "rest"),
            lap(4, 40, 3),
            ev(5, "remove", 50, target=1),
        ],
        None,
    ),
    "no_lap_types_unchanged": (
        "none",
        [START, lap(1, 10, 0, "inhale"), lap(2, 20, 1), ev(3, "stop", 30)],
        None,
    ),
    # After the step, the first lap is the first type; Walk is named; the next wraps to Run.
    "laps_after_steps": (
        "three_types",
        [START, ev(1, "next", 60, seg=0), lap(2, 120, 1, "walk"), lap(3, 180, 2), ev(4, "stop", 240)],
        None,
    ),
    # §2.9: the lift's Rest, removed by the re-press inside the grace window; the slide to Hold then
    # sees no boundary (seg 0).
    "lap_removed_within_grace_is_unbroken": (
        "smoke",
        [START, lap(1, 30, 0, "rest"), ev(2, "remove", 32, target=1), lap(3, 40, 0, "hold")],
        None,
    ),
    # §1.3: marks.
    "mark_applied": (
        "none",
        [START, lap(1, 60, 0), mark(2, 90, kind="later"), mark(3, 30, "cough"), mark(4, 30)],
        None,
    ),
    "mark_before_start": ("none", [START, mark(1, -10), mark(2, 0)], None),
    "mark_after_stop": ("none", [START, ev(1, "stop", 100), mark(2, 150), mark(3, 100)], None),
    "mark_removed": (
        "none",
        [
            START,
            mark(1, 30, "cough"),
            mark(2, 40),
            ev(3, "remove", 50, target=1),
            ev(4, "remove", 35, target=2),
        ],
        None,
    ),
    # 2 applies; 3 lands on the start (out); 4 is later than its own stamp (out); 5 moves a removed mark.
    "mark_moved": (
        "none",
        [
            START,
            mark(1, 30),
            mv(2, 1, 50, 20),
            mv(3, 1, 51, 0),
            mv(4, 1, 52, 60),
            mark(5, 40),
            ev(6, "remove", 45, target=5),
            mv(7, 5, 53, 10),
        ],
        None,
    ),
    "mark_late_merge": ("none", [START, lap(1, 60, 0), ev(2, "stop", 100), mark(3, 70, "late")], None),
    # §1.4: the bad-data flag.
    "exclude_lap": (
        "tiktok",
        [START, lap(1, 60, 0), lap(2, 120, 1), exclude(3, 1, 130), ev(4, "stop", 180)],
        None,
    ),
    "exclude_first_segment": (
        "tiktok",
        [START, lap(1, 60, 0), exclude(2, RUN, 70), ev(3, "stop", 120)],
        None,
    ),
    # By arrival, not by `at`: the false (stamped earlier) arrives last and wins on lap 1; true wins on lap 2.
    "exclude_last_wins": (
        "tiktok",
        [
            START,
            lap(1, 60, 0),
            lap(2, 120, 1),
            exclude(3, 1, 130),
            exclude(4, 1, 125, False),
            exclude(5, 2, 131, False),
            exclude(6, 2, 132),
        ],
        None,
    ),
    # 3 flags a lap that is then removed (`deleted`); 5 flags a stale tap (`no_target`); 6 arrives
    # before its target (`no_target`, for good); 8 flags a pause (`no_target`).
    "exclude_removed_target": (
        "tiktok",
        [
            START,
            lap(1, 60, 0),
            exclude(3, 1, 70),
            ev(2, "remove", 80, target=1),
            lap(4, 90, 5),
            exclude(5, 4, 95),
            exclude(6, 7, 96),
            lap(7, 100, 0),
            ev(9, "pause", 110),
            exclude(8, 9, 111),
        ],
        None,
    ),
    "exclude_open_segment": ("tiktok", [START, lap(1, 60, 0), exclude(2, 1, 70)], None),
    # §1.5: the start and the end move.
    "move_start_earlier": ("none", [START, lap(1, 60, 0), mv(2, RUN, 90, -30)], None),
    "move_start_later": ("none", [START, lap(1, 60, 0), ev(2, "stop", 120), mv(3, RUN, 200, 30)], None),
    # A pause at 20: `to` 25 is past it, 20 on it. 25 hours back is past the 24. The run ends an hour
    # short of 7 days, so 2 hours back breaks the 7-day bound though it is inside the 24 hours. The
    # last is later than its own stamp. A merged start (another id) is no target.
    "move_start_out_of_range": (
        "none",
        [
            START,
            ev(10, "start", 3),
            ev(1, "pause", 20),
            ev(2, "resume", 30, pause=1),
            lap(3, 60, 0),
            ev(4, "stop", WEEK - 3600),
            mv(5, RUN, WEEK, 25),
            mv(6, RUN, WEEK, 20),
            mv(7, RUN, WEEK, -25 * 3600),
            mv(8, RUN, WEEK, -2 * 3600),
            mv(9, RUN, 5, 10),
            mv(11, 10, WEEK, 1),
        ],
        None,
    ),
    # Earlier (100), then later (150); 60 is on the last boundary; 210 is past the move's own stamp.
    "move_stop": (
        "none",
        [
            START,
            lap(1, 60, 0),
            ev(2, "stop", 120),
            mv(3, 2, 200, 100),
            mv(4, 2, 200, 150),
            mv(5, 2, 200, 60),
            mv(6, 2, 200, 210),
        ],
        None,
    ),
    "move_stop_reopened_is_no_target": (
        "none",
        [START, lap(1, 60, 0), ev(2, "stop", 100), ev(3, "reopen", 150, target=2), mv(4, 2, 160, 90)],
        None,
    ),
    # Stopped while paused (pause from 60): the stop moves both ways and the pause's end follows;
    # 60 is on the pause's start.
    "move_stop_paused_run": (
        "none",
        [
            START,
            ev(1, "pause", 60),
            ev(2, "stop", 100),
            mv(3, 2, 300, 80),
            mv(4, 2, 300, 150),
            mv(5, 2, 300, 60),
        ],
        None,
    ),
    # One second past 7 days is out; exactly 7 days applies.
    "move_stop_seven_days": (
        "none",
        [START, ev(1, "stop", 6 * DAY), mv(2, 1, 8 * DAY, WEEK + 1), mv(3, 1, 8 * DAY, WEEK)],
        None,
    ),
    # §1.6: the automatic stop is a stop. A manual stop after it is `already_closed`; a late lap
    # stamped before it merges; one stamped after it is `after_stop`.
    "auto_stop_is_an_ordinary_stop": (
        "smoke",
        [*_STUCK, ev(3, "stop", 400), lap(4, 100, 1, "exhale"), lap(5, 380, 2, "rest")],
        None,
    ),
    "auto_stop_excludes_while_terminal": ("smoke", _STUCK, None),
    # An explicit exclude(false) on the stuck lap wins over the derived flag; auto_ended stays.
    "auto_stop_sets_auto_ended": ("smoke", [*_STUCK, exclude(3, 1, 400, False)], None),
    "reopen_active_restores_lap_whole": ("smoke", [*_STUCK, carry_on(3, 2, 2000)], None),
    # The lap at 600 moves back to 300, across where a pause gap [360, 500] would be a wall.
    "reopen_active_is_no_wall": (
        "smoke",
        [*_STUCK, carry_on(3, 2, 500), lap(4, 600, 1), mv(5, 4, 700, 300)],
        None,
    ),
    "reopen_pause_unchanged": (
        "smoke",
        [*_STUCK, ev(3, "reopen", 500, target=2, gap="pause"), lap(4, 600, 1), mv(5, 4, 700, 300)],
        None,
    ),
    "reopen_active_manual_stop_arrives_before_reopen": (
        "smoke",
        [*_STUCK, ev(3, "stop", 400), carry_on(4, 2, 500)],
        None,
    ),
    "reopen_active_manual_stop_arrives_after_reopen": (
        "smoke",
        [*_STUCK, carry_on(3, 2, 500), ev(4, "stop", 600)],
        None,
    ),
    "reopen_active_reverted_by_discard": (
        "smoke",
        [*_STUCK, carry_on(3, 2, 500), ev(4, "discard", 600)],
        None,
    ),
    # What a device holding only the entry (its timing has auto_ended) shows once its queued
    # reopen with gap "active" is applied: the run's one segment open again from its start.
    "reopen_active_from_entry_only": ("smoke", [START, auto_stop(1, 300), carry_on(2, 1, 900)], None),
    # A lap stamped after the automatic stop is `after_stop` until the owner carries on.
    "reopen_active_revives_after_stop_taps": (
        "smoke",
        [*_STUCK, lap(3, 400, 1, "exhale"), carry_on(4, 2, 500)],
        None,
    ),
    # last_activity_at: a resume (90) is later than the open segment's start (60).
    "last_activity_at_cases": (
        "smoke",
        [START, lap(1, 60, 0), ev(2, "pause", 70), ev(3, "resume", 90, pause=2)],
        None,
    ),
    "last_activity_at_open_segment": ("smoke", [START, lap(1, 60, 0), mv(2, 1, 100, 45)], None),
    "last_activity_at_reopen": ("smoke", [*_STUCK, carry_on(3, 2, 2000)], None),
    "last_activity_at_paused": ("smoke", [START, lap(1, 60, 0), ev(2, "pause", 70)], None),
    "last_activity_at_stopped": ("smoke", [START, lap(1, 60, 0), ev(2, "stop", 70)], None),
    # The LAST applied reopen by arrival, not the latest: the second Carry on is stamped earlier
    # than the first, and the limit runs from it.
    "last_activity_at_last_reopen_wins": (
        "smoke",
        [START, ev(1, "stop", 300), carry_on(2, 1, 1000), ev(3, "stop", 500), carry_on(4, 3, 600)],
        None,
    ),
    # Nothing is moved past 7 days after the start event, on an open run either: a stop, the
    # automatic one included, must still fit after it. Up to the limit, but not onto it, is fine.
    "move_past_seven_days_is_out_of_range": (
        "smoke",
        [
            START,
            ev(1, "pause", 10),
            ev(2, "resume", WEEK - 100, pause=1),
            mv(3, 2, WEEK + 120, WEEK + 60),
            mv(4, 2, WEEK - 10, WEEK - 50),
        ],
        None,
    ),
    # The limit itself is refused too: the latest stop lands exactly there, and a move's window
    # is strict, so a boundary moved onto it would turn `out_of_range` once the run is stopped.
    # One millisecond before is fine, and stays applied under a stop at the limit.
    "move_to_exactly_seven_days_is_out_of_range": (
        "smoke",
        [
            START,
            ev(1, "pause", 10),
            ev(2, "resume", WEEK - 100, pause=1),
            mv(3, 2, WEEK + 120, WEEK),
            mv(4, 2, WEEK + 130, WEEK - 0.001),
            ev(5, "stop", WEEK),
        ],
        None,
    ),
}
assert not set(V6) & set(CASES)

# Stored timings decoded as every client decodes ``entries.timing`` (timers2.md §3.3): a pre-v2
# timing has no event ids, no lap types and no terminal id; each reads back null.
PRE_V2_TIMING: dict[str, Any] = {
    "started_at": "2026-10-23T08:00:00Z",
    "ended_at": "2026-10-23T08:01:30Z",
    "active_ms": 80_000,
    "paused_ms": 10_000,
    "complete": True,
    "edited": False,
    "segments": [
        {
            "kind": "lap",
            "step": None,
            "label": "Lap 1",
            "started_at": "2026-10-23T08:00:00Z",
            "ended_at": "2026-10-23T08:01:00Z",
            "active_ms": 50_000,
            "paused_ms": 10_000,
        },
        {
            "kind": "lap",
            "step": None,
            "label": "Lap 2",
            "started_at": "2026-10-23T08:01:00Z",
            "ended_at": "2026-10-23T08:01:30Z",
            "active_ms": 30_000,
            "paused_ms": 0,
        },
    ],
    "skipped": [],
    "pauses": [{"start": "2026-10-23T08:00:20Z", "end": "2026-10-23T08:00:30Z"}],
}
TIMINGS: dict[str, dict[str, Any]] = {"timing-pre-v2-null-ids": PRE_V2_TIMING}


def to_event(d: dict[str, Any]) -> Event:
    return Event(
        id=d["id"],
        type=d["type"],
        at=run_fold.parse_instant(d["at"]),
        seg=d["seg"],
        step=d["step"],
        pause_id=d["pause_id"],
        target=d["target"],
        to=None if d["to"] is None else run_fold.parse_instant(d["to"]),
        lap_type=d.get("lap_type"),
        label=d.get("label"),
        kind=d.get("kind"),
        excluded=d.get("excluded"),
        gap=d.get("gap"),
        auto=d.get("auto"),
    )


def to_timer(d: dict[str, Any]) -> Timer:
    """The fold's view of a served timer: steps and lap types (alerts and variables aren't
    fold inputs)."""
    return Timer(
        steps=[Step(s["key"], s["label"]) for s in d["steps"]],
        laps=[LapType(t["key"], t["label"]) for t in d["laps"]],
    )


def timer_of(name: str) -> Timer:
    return to_timer(TIMER_SETS[name])


def fold_case(
    timer: str, events: list[dict[str, Any]], frozen: tuple[int, FrozenReason] | None
) -> run_fold.RunState:
    return run_fold.fold(
        RUN,
        timer_of(timer),
        [to_event(e) for e in events],
        frozen=None if frozen is None else Frozen(*frozen),
    )


def case(
    name: str, timer: str, events: list[dict[str, Any]], frozen: tuple[int, FrozenReason] | None
) -> dict[str, Any]:
    state = fold_case(timer, events, frozen)
    timing = run_fold.project_timing(state, timer_of(timer)) if state.status == "stopped" else None
    return {
        "name": name,
        "timer": timer,
        "events": events,
        "frozen": None if frozen is None else {"after": frozen[0], "reason": frozen[1]},
        "expected": {
            "state": run_fold.state_json(state),
            "timing": None if timing is None else run_fold.timing_json(timing),
        },
    }


def build() -> dict[str, Any]:
    return {
        "meta": {
            "generator": "backend/tests/test_run_fold_vectors.py",
            "generator_version": GENERATOR_VERSION,
            "run_id": RUN,
            "max_run_ms": run_fold.MAX_RUN_MS,
            "semantics": [
                "docs/specs/timers.md §4 (the fold), §2.3 (timing), as changed by docs/specs/timers2.md "
                "§3 (fold v4; its §3.4 pseudocode is normative). Parse every `at` to integer epoch "
                "milliseconds, truncating sub-millisecond digits (never rounding, never through a float "
                "or a Date); all arithmetic is integer.",
                "fold(run_id, timer, events, frozen): `timer` is timer_sets[case.timer], a normalised "
                "Timer v2 (timers2.md §1); the fold reads its steps and lap types only. "
                "Events are in server arrival order. "
                "Pass 1, arrival: "
                "skip an id already seen (ids compared lowercase; the first occurrence wins); `finish` "
                "gets no effect (the server decides it); with `frozen`, every event at arrival index >= "
                "frozen.after is void with frozen.reason and not folded; a `start` is applied if its id is "
                "run_id, else void `merged`; the first `stop`/`discard` is the terminal, later ones void "
                "`already_closed`; a `stop` before the start is void `before_start`, one more than "
                "max_run_ms after it void `too_long`, whenever it arrives (checked before "
                "`already_closed`), and neither closes the run. A stop ends the open reopen transaction.",
                "Pass 1, reopen (target = a stop): `no_target` unless that stop was seen; `already_closed` "
                "when the terminal is a discard; `not_stopped` unless the target is the current terminal; "
                "`stale` if at <= the stop's at; `too_long` past max_run_ms; else applied: the terminal "
                "clears, (stop, reopen) is the open transaction and a role pair. A discard while a "
                "transaction is open reverts it: the reopen becomes void `reverted`, the stop is the "
                "terminal again (re-applied if it had been removed, that remove void `no_target`), the "
                "pair is no longer a role, and the discard is applied. remove: `no_target` unless the "
                "target was seen, isn't removed yet, at > target.at, and it is a pause, a lap, or a stop "
                "of a current role pair (that stop becomes void `deleted`; its reopen stays applied). No "
                "7-day bound on remove. Effects are recomputed from scratch on every fold.",
                "Pass 2, by (at, rank, lowercase id) ascending: each role pair's stop is a gap pause "
                "(rank 0, id = the stop's; left out when the stop is removed) and its reopen a gap resume "
                "(rank 2, id = the reopen's); user events rank 1, where a resume with the same at as the "
                "pause its pause_id names sorts right after that pause (several such resumes by "
                "lowercase id). Roles outside [start, terminal.at] are skipped; they get no effect. A gap "
                "pause opens a pause if none is open and takes it over (pause id = the stop's); a gap "
                "resume ends whatever pause is open. User events: void `before_start` if at < start; "
                "`after_stop` if at > terminal.at; `too_long` if at > start + max_run_ms; a removed event "
                "is `deleted` (a removed lap whose seg matched becomes a ghost (lap.at, remove.at)); a "
                "resume naming a removed pause is `deleted`; next/lap/skip with seg != expected: `stale`, "
                "where expected = closed segments + ghosts with ghost.at < at < ghost.removed_at. next "
                "closes the open segment and opens the next pending step (a lap "
                "when none is left); lap closes it and opens a lap (pending unchanged). skip on a step "
                "segment must name that step (else `stale`): it joins `skipped` and the open segment is "
                "relabelled to the next pending step (or a lap); skip on a lap: `no_step` if nothing is "
                "pending, `stale` unless it names the head of pending, which joins `skipped`. pause: "
                "`already_paused` if paused. resume: `not_paused` if not paused, `stale` unless pause_id "
                "is the open pause's id; else the pause [paused_since, at) closes.",
                "Fold v5 (docs/specs/lap-move.md §3.3, normative): `move` (target, to; `to` is an instant "
                "like `at`). Pass 1, after the duplicate and frozen checks: `no_target` (for good) unless "
                "the target was seen BEFORE the move in arrival order and is a next, lap, pause or resume; "
                "else it waits for pass 3. Pass 2 is unchanged (moves never reach it: `seg` checks use the "
                "original instants) but records each pause's provenance: start_id = the applied user pause "
                "that opened it (null when a gap pause opened it; a gap taking over an open user pause "
                "keeps it), end_id = the applied user resume that ended it (null for a gap resume or the "
                "stop). Pass 3, after pass 2 and the stop's end of an open pause, before the terminal "
                "closes the open segment: boundaries b_1..b_n are the openers of segments 1..n (closed, "
                "then open), b_0 = start (fixed), b_end = the terminal stop's at (none unless stopped); "
                "pause edges are every folded pause in time order (gap pauses included, the open one last)."
                " Walls: (S.at, R.at) of every role pair whose stop isn't removed, with S.at in the run. "
                "For each move in arrival order: `deleted` if its target is removed or is a resume whose "
                "pause_id is removed; `no_target` unless the target is a boundary's opener id, a pause's "
                "start_id or a pause's end_id (never a pause's id); `out_of_range` unless lo < to < hi and "
                "to <= the move's own at; else applied and that instant becomes `to` (later moves see it). "
                "x is in gap (S, R) iff S <= x <= R. wall_lo(x) = max over walls of (S if x in it, R if R <"
                " x, else -inf); wall_hi(x) = min over walls of (R if x in it, S if S > x, else +inf). b_k:"
                " lo = max(b_{k-1} (b_0 for k = 1), wall_lo), hi = min(b_{k+1}, else b_end, else +inf; "
                "wall_hi). Pause j start: lo = max(b_0, pause j-1's end, wall_lo), hi = min(its end if "
                "closed, b_end, wall_hi). Pause j end: lo = max(its start, wall_lo), hi = min(pause j+1's "
                "start, b_end, wall_hi). All at current instants. Then every segment, pause and "
                "paused_since is rebuilt from the final instants and paused_ms recomputed (closed and open "
                "pauses).",
                "Terminal stop: an open pause ends at the stop, the open segment closes at it, status "
                "`stopped` (the server says `finishing` while required answers are missing). Discard: "
                "status `discarded`, no open segment or pause. Otherwise `paused` or `running`.",
                "Segments: pauses stay whole; a segment's paused_ms is its overlap with them (an open pause"
                " covers up to the segment's end: measure it to that end, not to a large sentinel), "
                "active_ms = length - paused_ms. Lap n (n counting lap segments from 1 in segment order, "
                "the open one included) has lap_type = laps[(n-1) mod |laps|].key and label '{that label} "
                "{(n-1) div |laps| + 1}', or lap_type null and 'Lap n' with no lap types; steps have "
                "lap_type null. open.index = closed segment count; next_step = head of pending while the "
                "run is open, else null. A segment's event_id/opened_by name the event that opened it "
                "(null/'start' for the first); a pause's id is its pause event's (a gap pause's is its "
                "stop's; the owner at its end), start_id/end_id its provenance (fold v5). terminal_id = the"
                " terminal stop's id (null unless stopped); lap_count = closed lap segments; next_lap_type "
                "= the type of lap number lap_count + (open is a lap ? 1 : 0) + 1 while open and typed, "
                "else null.",
                "Instants out: UTC, 'Z', six fraction digits only when the millisecond part is not zero "
                "(how the API writes them). Compare by parsing to milliseconds or as strings.",
                "timing (stopped runs only): started_at, ended_at, paused_ms = sum of pauses, active_ms "
                "= ended - started - paused_ms, complete = the version has no steps, or every one of its "
                "steps has a segment and none was skipped; edited = false; and the state's segments, "
                "skipped, pauses and terminal_id.",
                "Fold v6 (docs/specs/run-epic.md §1, normative; `cases_v6` need it, `cases` fold the same "
                "under v5 and v6). An event may carry lap_type (lap), label and kind (mark), excluded "
                "(exclude), gap (reopen) and auto (stop); a key that is absent reads null. "
                "Lap types (§1.2), replacing the ordinal rule above: walk the final lap segments in time "
                "order (the open one last). With no lap types: lap_type null, label 'Lap n'. Else a lap "
                "whose opener's lap_type is one of the timer's keys has that type (an unknown key reads as "
                "none); any other lap takes the type after the previous lap's in the timer's order, "
                "wrapping, and the first lap the first type; the label is '{type label} {k}', k counting "
                "the laps of that type so far. next_lap_type = the type an unnamed lap would take after "
                "the open segment (after the previous lap's while a step is open).",
                "mark (§1.3): collected in pass 1 after the duplicate and frozen checks, never in pass 2. "
                "After pass 3, each in arrival order: `deleted` if an applied remove targets it; "
                "`before_start` if its instant is before the run's start; `after_stop` if the run is "
                "stopped and it is after the end; `too_long` if more than max_run_ms after the start "
                "(start, end and its own instant after any move); else applied and listed in `marks` "
                "(state and timing) as {id, at, label, kind ('mark' when absent)}, sorted by (at, id). "
                "remove may target a mark, under remove's usual rule (seen, not removed, remove.at > "
                "the mark's at).",
                "exclude (§1.4): pass 1, `no_target` unless the target was seen before it and is a start, "
                "next or lap; else after pass 3, in arrival order: `deleted` if the target is removed; "
                "`no_target` unless the target opened a final segment, closed or open (the run id opens "
                "the first; a stale tap, a merged start and a discarded run's open segment open none); "
                "else applied, and the last applied one of a target sets that segment's `excluded`.",
                "move, new targets (§1.5), judged in pass 3 in arrival order with the others; all bounds "
                "strict. The run's own start: lo = the ORIGINAL start - 24 h; hi = min(b_1, the first "
                "pause edge's start, the smallest wall S, b_end, the move's at); `out_of_range` outside, "
                "and when stopped and b_end - to > max_run_ms; else b_0 = to. A stop: `no_target` unless "
                "it is the terminal stop; lo = max(the last boundary (b_0 if none), the last pause's end, "
                "the largest wall R); hi = the move's at; when the stop ended the open pause (the run was "
                "stopped while paused), that pause's START replaces its end in lo and its end becomes "
                "`to`; `out_of_range` outside, and when to - b_0 > max_run_ms; else b_end = to. A mark: "
                "lo = b_0, hi = min(b_end, the move's at); gaps are no walls; else its instant = to. "
                "started_at, ended_at, the first segment's start and the last one's end follow. Pass 2 "
                "and `before_start`/`after_stop`/`too_long` of taps use the ORIGINAL start and stop.",
                "reopen with gap 'active' (§1.6): judged as any reopen, but its (stop, reopen) pair is no "
                "gap pause, no gap resume and no wall (a remove of that stop is `no_target`); a discard "
                "reverts it like any reopen. A stop with auto true is an ordinary stop; while it is the "
                "terminal, timing.auto_ended is true and the segment it closed is excluded unless an "
                "applied exclude of that segment says otherwise. last_activity_at (open runs; else null) "
                "= max(the open segment's start, the last closed pause's end, the at of the LAST applied "
                "reopen by arrival: the one the run is open by; an earlier one never counts, whatever "
                "its at). A move of a lap or a pause edge to later than 7 days after the start event "
                "is out_of_range, on an open run too.",
                "timings: stored entry timings as clients decode them; `expected` is the timing as "
                "served. A pre-v2 timing's terminal_id, lap_type, event_id, opened_by and pause ids read "
                "null.",
            ],
        },
        "timer_sets": TIMER_SETS,
        "cases": [case(name, *spec) for name, spec in CASES.items()],
        "cases_v6": [case(name, *spec) for name, spec in V6.items()],
        "timings": [
            {
                "name": name,
                "stored": stored,
                "expected": run_fold.timing_json(run_fold.timing_from_json(stored)),
            }
            for name, stored in TIMINGS.items()
        ],
    }


def test_run_fold_vectors_match_committed() -> None:
    check_or_write(PATH, dump_cases(build()))


def effects(name: str) -> dict[str, tuple[str, str | None]]:
    state = fold_case(*CASES[name])
    return {k: (v.effect, v.reason) for k, v in state.effects.items()}


def reasons(name: str) -> list[str | None]:
    return sorted((r for _, r in effects(name).values() if r is not None), key=str)


def test_vectors_cover_timers2() -> None:
    """timers2.md §12.1: every v4 case the spec names is present (the list is read from the
    spec), the generator is at version 4 and the timer sets are §3.1's."""
    built = build()
    names = {c["name"] for c in built["cases"]} | {t["name"] for t in built.get("timings", [])}
    missing = [name for name in run_fold_v4_cases() if name not in names]
    assert not missing, missing
    assert built["meta"]["generator_version"] == 6  # run-epic.md §1.10: fold v6
    # ... and run-epic.md's `smoke`, for the v6 cases.
    assert list(built["timer_sets"]) == ["none", "two", "three", "renamed", "tiktok", "three_types", "smoke"]


def test_vectors_cover_the_spec() -> None:
    """timers.md §13.1: every named case is present and does what its name says."""
    built = {c["name"]: c["expected"] for c in build()["cases"]}
    trunc = built["sub-millisecond-instants-truncated"]["timing"]
    assert trunc["started_at"] == "2026-10-23T08:00:00Z"
    assert trunc["ended_at"] == "2026-10-23T08:00:02.002000Z"
    assert trunc["active_ms"] + trunc["paused_ms"] == 2002
    assert sum(s["active_ms"] for s in trunc["segments"]) == trunc["active_ms"]
    assert built["no-steps-start-stop"]["timing"]["active_ms"] == 442_000
    assert [s["label"] for s in built["laps"]["timing"]["segments"]] == ["Lap 1", "Lap 2", "Lap 3"]
    assert [s["step"] for s in built["three-steps-all-done"]["timing"]["segments"]] == [
        "shower",
        "breakfast",
        "dress",
    ]
    assert [s["kind"] for s in built["next-after-last-step"]["timing"]["segments"]] == [
        "step",
        "step",
        "lap",
        "lap",
    ]
    assert built["skip-on-a-step"]["timing"]["skipped"] == ["shower"]
    assert built["skip-from-a-lap"]["timing"]["skipped"] == ["breakfast"]
    assert reasons("double-tapped-skip") == ["stale"]
    assert effects("skip-stale-seg")[eid(3)] == ("void", "stale")
    assert effects("client-stop-before-start")[eid(3)] == ("void", "before_start")
    assert effects("resume-at-the-pause-instant")[eid(3)] == ("applied", None)
    assert built["resume-at-the-pause-instant"]["timing"]["paused_ms"] == 0
    assert built["stopped-before-the-last-step"]["timing"]["complete"] is False
    assert effects("resume-at-the-pause-instant-mixed-case")[LOWER_RESUME.lower()] == ("applied", None)
    assert built["resume-at-the-pause-instant-mixed-case"]["timing"]["paused_ms"] == 0
    assert [s["active_ms"] for s in built["next-at-the-start-instant"]["timing"]["segments"]] == [0, 50_000]
    open_pause = built["next-while-paused-pause-open"]["state"]
    assert (open_pause["status"], open_pause["paused_since"]) == ("paused", at(60))
    assert [(s["active_ms"], s["paused_ms"]) for s in open_pause["segments"]] == [(60_000, 30_000)]
    assert effects("uppercase-run-id")[RUN] == ("applied", None)
    assert built["uppercase-run-id"]["timing"]["active_ms"] == 60_000
    assert built["three-steps-all-done"]["timing"]["complete"] is True
    assert built["pause-resume"]["timing"]["paused_ms"] == 30_000
    assert reasons("resume-naming-an-older-pause") == ["stale"]
    assert built["next-while-paused"]["timing"]["segments"][1]["paused_ms"] == 60_000
    assert built["stop-while-paused"]["timing"]["pauses"][-1]["end"] == at(100)
    assert reasons("double-next-two-devices") == ["stale"]
    assert effects("double-next-two-devices")[eid(1)] == ("applied", None)
    assert reasons("offline-taps-after-stop") == ["after_stop"]
    assert effects("offline-taps-after-stop")[eid(2)] == ("applied", None)
    assert effects("late-merge-turns-next-stale")[eid(1)] == ("void", "stale")
    assert effects("edited-run-late-taps")[eid(3)] == ("void", "run_edited")
    assert effects("edited-run-late-taps")[eid(1)] == ("applied", None)
    assert reasons("two-stops") == ["already_closed"]
    assert built["discard-then-stop"]["state"]["status"] == "discarded"
    assert reasons("discard-then-stop") == ["already_closed"]
    assert effects("equal-at-tie-break-by-id")[LOWER_A.lower()] == ("applied", None)
    assert effects("equal-at-tie-break-by-id")[UPPER_B.lower()] == ("void", "stale")
    assert reasons("events-before-start") == ["before_start", "before_start"]
    assert reasons("too-long") == ["too_long", "too_long"]
    assert reasons("merged-start") == ["merged"]
    assert reasons("skip-from-a-lap-no-step") == ["no_step"]
    assert reasons("double-pause-and-stray-resume") == ["already_paused", "not_paused"]
    assert effects("after-stop-beyond-the-limit")[eid(2)] == ("void", "after_stop")
    paused_open = built["next-twice-while-paused-open"]["state"]
    segments = [(s["active_ms"], s["paused_ms"]) for s in paused_open["segments"]]
    assert segments == [(30_000, 30_000), (0, 40_000)]
    discarded = built["pause-then-discard"]["state"]
    assert (discarded["status"], discarded["paused_since"]) == ("discarded", None)
    assert [s["paused_ms"] for s in discarded["segments"]] == [0]
    assert effects("resume-uppercase-pause-id")[eid(2)] == ("applied", None)
    assert built["resume-uppercase-pause-id"]["timing"]["paused_ms"] == 30_000
    assert effects("replayed-event-id-case") == dict.fromkeys((RUN, eid(1), eid(2)), ("applied", None))
    assert len(built["replayed-event-id-case"]["timing"]["segments"]) == 2


def eff(name: str, n: int) -> tuple[str, str | None]:
    return effects(name)[eid(n)]


def labels(name: str) -> list[str]:
    return [s.label for s in fold_case(*CASES[name]).segments]


def spans(name: str) -> list[tuple[float, float, int, int]]:
    """(start s, end s, active s, paused s) per closed segment."""
    return [
        ((s.started_at - T0) / 1000, (s.ended_at - T0) / 1000, s.active_ms // 1000, s.paused_ms // 1000)
        for s in fold_case(*CASES[name]).segments
    ]


def gaps(name: str) -> list[tuple[float, float, str | None]]:
    return [((p.start - T0) / 1000, (p.end - T0) / 1000, p.id) for p in fold_case(*CASES[name]).pauses]


def test_v4_vectors_do_what_their_names_say() -> None:
    """timers2.md §3 and the worked examples of §6, one assert group per §12.1 case."""
    assert labels("renamed-laps") == ["Cig 1", "Cig 2", "Cig 3"]
    assert labels("tiktok-cycle") == ["Run 1", "Rest 1", "Run 2", "Rest 2", "Run 3"]
    assert labels("three-types-with-step") == ["Warmup", "Run 1", "Rest 1", "Walk 1", "Run 2", "Rest 2"]
    assert [s.lap_type for s in fold_case(*CASES["three-types-with-step"]).segments] == [
        None, "run", "rest", "walk", "run", "rest"
    ]  # fmt: skip
    # §6.1
    accidental = fold_case(*CASES["reopen-accidental-stop"])
    assert spans("reopen-accidental-stop") == [(0, 60, 60, 0), (60, 150, 70, 20), (150, 180, 30, 0)]
    assert gaps("reopen-accidental-stop") == [(90, 110, eid(2))]
    assert (accidental.terminal_id, accidental.lap_count) == (eid(5), 3)
    assert labels("reopen-then-restop-labels") == ["Cig 1", "Cig 2", "Cig 3"]
    assert eff("reopen-not-terminal", 3) == ("void", "not_stopped")
    assert eff("reopen-unknown-target", 2) == ("void", "no_target")
    assert eff("reopen-after-discard", 3) == ("void", "already_closed")
    assert eff("reopen-stale-at", 2) == ("void", "stale")
    assert eff("reopen-too-long", 2) == ("void", "too_long")
    assert (eff("reopen-double-tap", 2), eff("reopen-double-tap", 3)) == (
        ("applied", None),
        ("void", "not_stopped"),
    )
    # §6.2
    reverted = fold_case(*CASES["reopen-revert-by-discard"])
    assert (reverted.status, reverted.terminal_id, spans("reopen-revert-by-discard")) == (
        "stopped", eid(1), [(0, 90, 90, 0)]
    )  # fmt: skip
    assert [eff("reopen-revert-by-discard", n) for n in (2, 3, 4)] == [
        ("void", "reverted"), ("void", "after_stop"), ("applied", None)
    ]  # fmt: skip
    again = fold_case(*CASES["reopen-revert-then-reopen-again"])
    assert (again.status, eff("reopen-revert-then-reopen-again", 4)) == ("running", ("applied", None))
    assert gaps("reopen-revert-then-reopen-again") == [(90, 160, eid(1))]
    second = fold_case(*CASES["reopen-second-stop-new-terminal"])
    assert (second.terminal_id, second.ended_at) == (eid(4), T0 + 120_000)
    nested = "stop-reopen-stop-reopen-discard-discard"
    assert [eff(nested, n) for n in (2, 4, 5, 6)] == [
        ("applied", None), ("void", "reverted"), ("applied", None), ("void", "already_closed")
    ]  # fmt: skip
    assert fold_case(*CASES[nested]).terminal_id == eid(3)
    twice = "stop-reopen-remove-gap-revert-reopen-remove-gap-revert"
    assert [eff(twice, n) for n in range(1, 8)] == [
        ("applied", None),
        ("void", "reverted"),
        ("void", "no_target"),
        ("applied", None),
        ("void", "reverted"),
        ("void", "no_target"),
        ("applied", None),
    ]
    offline = fold_case(*CASES["reopen-offline-stop-earlier-than-reopen"])
    assert (offline.terminal_id, eff("reopen-offline-stop-earlier-than-reopen", 3)) == (
        eid(4),
        ("void", "after_stop"),
    )
    assert gaps("reopen-offline-stop-earlier-than-reopen") == [(10, 20, eid(1))]
    assert gaps("reopen-while-paused-ends-pause") == [(30, 90, eid(2))]
    assert eff("reopen-while-paused-ends-pause", 4) == ("void", "not_paused")
    inside = "reopen-gap-removed-user-pause-inside-gap"
    assert (gaps(inside), eff(inside, 5)) == ([(70, 90, eid(4))], ("void", "not_paused"))
    assert eff("resume-inside-gap-stale", 4) == ("void", "stale")
    assert gaps("resume-inside-gap-stale") == [(30, 90, eid(2))]
    assert eff("gap-pause-equal-time-user-resume", 4) == ("void", "stale")
    assert eff("gap-resume-equal-time-user-pause", 3) == ("void", "already_paused")
    assert gaps("two-gap-pauses-equal-time") == [(60, 80, eid(3))]  # the later stop id takes over
    # §6.6
    assert eff("reopen-lap-inside-gap", 3) == ("applied", None)
    assert spans("reopen-lap-inside-gap") == [(0, 60, 60, 0), (60, 130, 60, 10), (130, 180, 30, 20)]
    assert gaps("reopen-lap-inside-gap") == [(120, 150, eid(2))]
    # §6.3 (a)
    assert [eff("remove-pause", n) for n in (1, 2)] == [("void", "deleted")] * 2
    assert (spans("remove-pause"), gaps("remove-pause")) == ([(0, 120, 120, 0)], [])
    assert eff("remove-pause-resume-deleted", 3) == ("void", "deleted")
    noop = "remove-void-pause-noop"
    assert (eff(noop, 3), gaps(noop)) == (("void", "deleted"), [(30, 60, eid(1))])
    which = "remove-pause-changes-which-pause-applies"
    assert ([eff(which, n) for n in (2, 3)], gaps(which)) == ([("applied", None)] * 2, [(40, 60, eid(2))])
    # §6.3 (b)
    assert (eff("remove-gap-pause", 1), eff("remove-gap-pause", 2)) == (
        ("void", "deleted"),
        ("applied", None),
    )
    assert (spans("remove-gap-pause"), gaps("remove-gap-pause")) == ([(0, 120, 120, 0)], [])
    assert spans("remove-lap-merges-previous") == [(0, 120, 120, 0)]
    # §6.4
    renumbered = fold_case(*CASES["remove-lap-renumbers-types"])
    assert labels("remove-lap-renumbers-types") == ["Run 1", "Rest 1", "Run 2"]
    assert renumbered.open is not None
    assert (renumbered.open.label, renumbered.open.lap_type) == ("Rest 2", "rest")
    assert (renumbered.next_lap_type, renumbered.lap_count) == ("run", 3)
    ghost = "remove-lap-ghost-keeps-later-lap-applied"
    assert [eff(ghost, n) for n in (2, 4)] == [("applied", None)] * 2
    assert spans("remove-two-laps-ghosts-stack") == [(0, 90, 90, 0), (90, 120, 30, 0)]
    assert eff("remove-two-laps-ghosts-stack", 3) == ("applied", None)
    assert eff("remove-stale-lap-no-ghost", 4) == ("applied", None)
    assert spans("remove-stale-lap-no-ghost") == [(0, 60, 60, 0), (60, 90, 30, 0), (90, 120, 30, 0)]
    # §6.5
    assert labels("remove-lap-after-stop-late-merge") == ["Cig 1", "Cig 2"]
    assert spans("remove-lap-after-stop-late-merge") == [(0, 65, 65, 0), (65, 180, 115, 0)]
    assert spans("remove-lap-after-stop-then-late-lap") == [
        (0, 65, 65, 0),
        (65, 120, 55, 0),
        (120, 180, 60, 0),
    ]
    assert eff("remove-years-later-applies", 4) == ("applied", None)
    assert eff("remove-next-is-no-target", 2) == ("void", "no_target")
    assert eff("remove-terminal-stop-no-target", 2) == ("void", "no_target")
    assert eff("remove-twice-no-target", 3) == ("void", "no_target")
    assert [eff("remove-at-before-target-no-target", n) for n in (2, 3)] == [("void", "no_target")] * 2
    restored = fold_case(*CASES["remove-then-revert-restores-stop"])
    assert (restored.terminal_id, eff("remove-then-revert-restores-stop", 1)) == (eid(1), ("applied", None))
    assert eff("remove-then-revert-restores-stop", 3) == ("void", "no_target")
    # §3.3 event ids
    ids = run_fold.project_timing(fold_case(*CASES["timing-carries-event-ids"]), timer_of("three_types"))
    assert ids.terminal_id == eid(7)
    assert [(s.event_id, s.opened_by) for s in ids.segments] == [
        (None, "start"),
        (eid(1), "next"),
        (eid(4), "lap"),
    ]
    assert [p.id for p in ids.pauses] == [eid(2), eid(5)]  # a gap pause carries its stop's id
    pre_v2 = next(t for t in build()["timings"] if t["name"] == "timing-pre-v2-null-ids")["expected"]
    assert pre_v2["terminal_id"] is None
    assert {(s["lap_type"], s["event_id"], s["opened_by"]) for s in pre_v2["segments"]} == {
        (None, None, None)
    }
    assert [p["id"] for p in pre_v2["pauses"]] == [None]
    assert eff("frozen-reopen-run-edited", 2) == ("void", "run_edited")
    assert eff("frozen-remove-entry-deleted", 4) == ("void", "entry_deleted")


def test_backdated_vectors_do_what_their_names_say() -> None:
    """lap-move.md §5.1, Phase A: what a backdated tap does to a fold v4 run."""
    applies = fold_case(*CASES["lap-backdated-applies"])
    assert applies.open is not None
    assert (applies.open.index, (applies.open.started_at - T0) / 1000) == (1, 70)
    assert labels("lap-backdated-typed") == ["Run 1", "Rest 1", "Run 2"]
    typed = fold_case(*CASES["lap-backdated-typed"])
    assert typed.open is not None
    assert typed.open.label == "Rest 2"
    assert spans("lap-backdated-crosses-pause") == [(0, 45, 30, 15)]
    crosses = fold_case(*CASES["lap-backdated-crosses-pause"])
    assert crosses.open is not None
    assert (crosses.open.started_at - T0) / 1000 == 45
    assert eff("lap-backdated-below-floor-skip-stale", 1) == ("void", "stale")
    assert eff("lap-backdated-below-floor-skip-stale", 2) == ("applied", None)
    assert eff("lap-backdated-in-ghost-window-stale", 4) == ("void", "stale")
    for name in ("lap-backdated-two-devices", "lap-backdated-two-devices-backdated-first"):
        assert eff(name, 1) == ("applied", None), name
        assert eff(name, 2) == ("void", "stale"), name
        assert spans(name) == [(0, 60, 60, 0)], name
    assert eff("next-backdated-remote-skip-stale", 1) == ("applied", None)
    assert eff("next-backdated-remote-skip-stale", 2) == ("void", "stale")
    spans_lap = fold_case(*CASES["pause-backdated-spans-lap"])
    assert spans("pause-backdated-spans-lap") == [(0, 60, 40, 20)]
    assert spans_lap.status == "paused"
    assert spans_lap.paused_since is not None
    assert (spans_lap.paused_since - T0) / 1000 == 40
    unseen = fold_case(*CASES["pause-backdated-unseen-resume-stale"])
    assert eff("pause-backdated-unseen-resume-stale", 2) == ("void", "already_paused")
    assert eff("pause-backdated-unseen-resume-stale", 3) == ("void", "stale")
    assert unseen.status == "paused"
    nxt = fold_case(*CASES["next-backdated"])
    assert nxt.open is not None
    assert (nxt.open.step, (nxt.open.started_at - T0) / 1000) == ("breakfast", 30)
    for name in ("backdated-then-queued-lap", "backdated-then-queued-lap-reversed"):
        assert spans(name) == [(0, 60, 60, 0), (60, 100, 40, 0)], name


def test_vectors_cover_lap_move_phase_a() -> None:
    """lap-move.md §5.1 names the Phase A fold cases; each is here."""
    spec = (FIXTURES_DIR.parents[1] / "docs" / "specs" / "lap-move.md").read_text()
    phase_a = spec[
        spec.index("**Phase A** (no fold generator") : spec.index("- A new `run-backdate-vectors.json`")
    ]
    named = set(re.findall(r"`([a-z]+(?:-[a-z0-9]+)+)`", phase_a))
    assert named, "no Phase A cases named"
    assert named <= set(CASES), sorted(named - set(CASES))


# lap-move.md §5.1, Phase B: the live clocks of every open Phase B case at "now" (its latest event
# `at`, in seconds): (open.started_at, the open segment's paused time so far).
OPEN_CLOCKS: dict[str, tuple[float, float]] = {
    "move-lap-earlier": (120, 0),
    "move-lap-later": (120, 0),
    "move-lap-out-of-range-before-previous": (120, 0),
    "move-lap-out-of-range-after-next": (120, 0),
    "move-lap-beyond-own-at": (100, 0),
    "move-lap-equal-to-neighbour-out-of-range": (120, 0),
    "move-open-segment-start": (50, 0),
    "move-open-pause-start": (60, 40),  # paused since 50 (moved from 80), "now" 100
    "move-closed-pause-across-open-segment-start": (60, 10),  # the pause now ends at 70
    "move-before-target-no-target": (60, 0),
    "move-twice-in-order": (120, 0),
    "move-second-judged-after-first": (45, 0),
    "move-of-move-no-target": (120, 0),
    "move-then-remove-deleted": (120, 0),
    "remove-then-move-deleted": (120, 0),
    "move-stale-lap-no-target": (60, 0),
    "move-then-late-tap-in-window-out-of-range": (80, 0),
    "move-offline-tap-seg-unaffected": (80, 0),
}


def test_phase_b_outputs_keep_t1_to_t5_and_the_live_clocks() -> None:
    """lap-move.md §5.1: every Phase B stopped output passes T1 to T5; every open one has the
    expected `open.started_at` and open-segment paused time."""
    for name, (timer, events, frozen) in PHASE_B.items():
        state = fold_case(timer, events, frozen)
        if state.status == "stopped":
            assert state.ended_at is not None
            run_fold.check_timing(run_fold.project_timing(state, timer_of(timer)), captured_at=state.ended_at)
            continue
        assert state.open is not None, name
        now = max(run_fold.parse_instant(e["at"]) for e in events)
        previous = state.segments[-1].ended_at if state.segments else state.started_at
        assert state.open.started_at == previous, name
        paused = run_fold._overlap(state.open.started_at, now, state.pauses, state.paused_since)
        assert ((state.open.started_at - T0) / 1000, paused / 1000) == OPEN_CLOCKS[name], name
    assert {n for n, c in PHASE_B.items() if fold_case(*c).status != "stopped"} == set(OPEN_CLOCKS)


def test_vectors_cover_lap_move_phase_b() -> None:
    """lap-move.md §5.1 names the Phase B fold cases (three bullet groups); each is here."""
    spec = (FIXTURES_DIR.parents[1] / "docs" / "specs" / "lap-move.md").read_text()
    phase_b = spec[
        spec.index("**Phase B** (`GENERATOR_VERSION") : spec.index("- Every Phase B stopped output")
    ]
    named = set(re.findall(r"`([a-z]+(?:-[a-z0-9]+)+)`", phase_b))
    assert len(named) > 40, sorted(named)
    # Fold v6 reverses two of them: the start and the terminal stop are move targets now.
    named -= {"move-start-no-target", "move-stop-no-target"}
    assert named == set(PHASE_B), (sorted(named - set(PHASE_B)), sorted(set(PHASE_B) - named))
    assert build()["meta"]["generator_version"] == 6


def moved(name: str) -> dict[int, tuple[str, str | None]]:
    """The effect of each move in the case, by event number."""
    _, events, _ = CASES[name]
    out = effects(name)
    return {int(e["id"][-12:]): out[e["id"].lower()] for e in events if e["type"] == "move"}


OK = ("applied", None)
OUT = ("void", "out_of_range")
NO = ("void", "no_target")
GONE = ("void", "deleted")


def pause_spans(name: str) -> list[tuple[float, float, str | None, str | None]]:
    """(start s, end s, start_id, end_id) per closed pause."""
    return [
        ((p.start - T0) / 1000, (p.end - T0) / 1000, p.start_id, p.end_id)
        for p in fold_case(*CASES[name]).pauses
    ]


def open_at(name: str) -> float:
    state = fold_case(*CASES[name])
    assert state.open is not None
    return (state.open.started_at - T0) / 1000


def test_phase_b_vectors_do_what_their_names_say() -> None:
    """lap-move.md §3.3, one assert group per Phase B case of §5.1."""
    # Windows and basics
    assert (moved("move-lap-earlier"), spans("move-lap-earlier")) == (
        {3: OK},
        [(0, 45, 45, 0), (45, 120, 75, 0)],
    )
    assert (moved("move-lap-later"), spans("move-lap-later")) == ({3: OK}, [(0, 90, 90, 0), (90, 120, 30, 0)])
    assert moved("move-lap-out-of-range-before-previous") == {3: OUT}
    assert moved("move-lap-out-of-range-after-next") == {3: OUT}
    assert spans("move-lap-out-of-range-after-next") == [(0, 60, 60, 0), (60, 120, 60, 0)]
    assert moved("move-lap-beyond-own-at") == {2: OUT, 3: OK}  # `to` may equal the move's `at`
    assert open_at("move-lap-beyond-own-at") == 100
    assert moved("move-lap-equal-to-neighbour-out-of-range") == {3: OUT, 4: OUT, 5: OUT}
    assert (moved("move-open-segment-start"), open_at("move-open-segment-start")) == ({2: OK}, 50)
    assert labels("move-next-step-boundary") == ["Shower", "Breakfast", "Lap 1"]
    assert spans("move-next-step-boundary") == [(0, 80, 80, 0), (80, 200, 120, 0), (200, 300, 100, 0)]
    assert pause_spans("move-pause-start") == [(20, 60, eid(1), eid(2))]
    assert spans("move-pause-start") == [(0, 90, 50, 40), (90, 120, 30, 0)]
    assert pause_spans("move-pause-end") == [(30, 70, eid(1), eid(2))]
    open_pause = fold_case(*CASES["move-open-pause-start"])
    assert (moved("move-open-pause-start"), open_pause.paused_since) == ({3: OK}, T0 + 50_000)
    assert spans("move-open-pause-start") == [(0, 60, 50, 10)]  # the open pause now reaches back into lap 1
    assert spans("move-lap-across-pause") == [(0, 40, 30, 10), (40, 120, 70, 10)]
    across = "move-closed-pause-across-open-segment-start"
    assert (spans(across), pause_spans(across), open_at(across)) == (
        [(0, 60, 30, 30)],
        [(30, 70, eid(1), eid(2))],
        60,
    )
    # Gaps and provenance
    assert moved("move-lap-into-gap-out-of-range") == {6: OUT}  # the next boundary (180) would allow it
    assert moved("move-lap-across-gap-out-of-range") == {6: OUT, 7: OUT}
    inside = "move-lap-inside-gap-stays-inside"
    assert (moved(inside), spans(inside)[1:]) == (
        {6: OUT, 7: OUT, 8: OK},
        [(60, 140, 40, 40), (140, 200, 50, 10)],
    )
    assert moved("move-lap-at-gap-stop-edge-stays-inside") == {5: OUT, 6: OK}
    assert spans("move-lap-at-gap-stop-edge-stays-inside") == [(0, 120, 100, 20), (120, 200, 50, 30)]
    assert moved("move-lap-at-gap-reopen-edge-stays-inside") == {5: OUT, 6: OK}
    assert spans("move-lap-at-gap-reopen-edge-stays-inside") == [(0, 130, 100, 30), (130, 200, 50, 20)]
    assert moved("move-lap-overlapping-gaps") == {7: OUT, 8: OUT, 9: OK, 11: OUT, 12: OK}  # every gap a wall
    assert moved("move-lap-shared-gap-edge") == {9: OUT, 10: OUT, 11: OUT, 12: OK}
    assert moved("move-lap-across-removed-gap-applies") == {7: OK}
    assert spans("move-lap-across-removed-gap-applies")[0] == (0, 170, 170, 0)
    assert moved("move-pause-into-gap-out-of-range") == {8: OUT, 9: OUT, 11: OUT, 12: OK}
    assert pause_spans("move-pause-into-gap-out-of-range")[1] == (90, 150, eid(10), None)
    takeover = "pause-open-across-stop-reopen"
    assert moved(takeover) == {6: OUT, 7: OK, 8: NO, 9: NO}  # start up to S.at; the gap's end isn't movable
    assert gaps(takeover) == [(45, 90, eid(2))]  # the owner is the gap's stop; the start is still the user's
    assert pause_spans(takeover) == [(45, 90, eid(1), None)]
    assert moved("move-gap-pause-start-no-target") == {5: NO, 6: NO}
    assert eff("move-gap-pause-start-no-target", 2) == ("void", "already_paused")
    assert moved("move-gap-edge-no-target") == {4: NO}
    removed_gap = "move-user-pause-in-removed-gap"
    assert (moved(removed_gap), pause_spans(removed_gap)) == ({7: OK, 8: NO}, [(65, 90, eid(4), None)])
    ids = run_fold.project_timing(fold_case(*CASES["timing-pause-start-end-id"]), timer_of("none"))
    assert [(p.id, p.start_id, p.end_id) for p in ids.pauses] == [
        (eid(1), eid(1), eid(2)),  # user pause, user resume
        (
            eid(4),
            eid(3),
            None,
        ),  # a user pause a gap took over: owner the stop, start the user's, end the gap's
        (eid(6), None, None),  # a gap pause
        (eid(8), eid(8), None),  # ended by the stop
    ]
    # Arrival and frozen
    assert moved("move-before-target-no-target") == {2: NO}
    assert (moved("move-twice-in-order"), spans("move-twice-in-order")[0]) == ({3: OK, 4: OK}, (0, 70, 70, 0))
    assert moved("move-second-judged-after-first") == {3: OK, 4: OK}
    assert spans("move-second-judged-after-first") == [(0, 30, 30, 0), (30, 45, 15, 0)]
    assert moved("move-of-move-no-target") == {3: OK, 4: NO}
    for name, move_n in (("move-then-remove-deleted", 3), ("remove-then-move-deleted", 4)):
        assert (moved(name), eff(name, 1), spans(name)) == ({move_n: GONE}, GONE, [(0, 120, 120, 0)]), name
    assert moved("move-resume-of-removed-pause-deleted") == {5: GONE}
    assert (moved("move-stale-lap-no-target"), eff("move-stale-lap-no-target", 2)) == (
        {3: NO},
        ("void", "stale"),
    )
    late = "move-then-late-tap-in-window-out-of-range"
    assert (moved(late), eff(late, 3), spans(late)) == ({2: OUT}, OK, [(0, 60, 60, 0), (60, 80, 20, 0)])
    offline = fold_case(*CASES["move-offline-tap-seg-unaffected"])
    assert (moved("move-offline-tap-seg-unaffected"), eff("move-offline-tap-seg-unaffected", 3)) == (
        {2: OK},
        OK,
    )
    assert (spans("move-offline-tap-seg-unaffected"), offline.skipped) == ([(0, 80, 80, 0)], ("breakfast",))
    merged = run_fold.project_timing(fold_case(*CASES["move-on-stopped-run-late-merge"]), timer_of("renamed"))
    assert (moved("move-on-stopped-run-late-merge"), merged.edited) == ({4: OK}, False)
    assert [s.label for s in merged.segments] == ["Cig 1", "Cig 2", "Cig 3"]
    assert spans("move-on-stopped-run-late-merge") == [(0, 60, 60, 0), (60, 100, 40, 0), (100, 180, 80, 0)]
    assert moved("frozen-move-run-edited") == {3: ("void", "run_edited")}
    assert moved("frozen-move-entry-deleted") == {3: ("void", "entry_deleted")}
    assert spans("frozen-move-run-edited") == [(0, 60, 60, 0), (60, 120, 60, 0)]
    assert labels("move-typed-laps-keep-labels") == ["Run 1", "Rest 1", "Run 2", "Rest 2"]
    assert spans("move-typed-laps-keep-labels")[1] == (60, 100, 40, 0)
