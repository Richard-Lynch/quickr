"""Backdated taps: the floor and the no-change check (docs/specs/lap-move.md §2.2).

A backdated tap is an ordinary ``lap``, ``next`` or ``pause`` whose ``at`` the user chose,
earlier than now ("Lap earlier…"). The fold already orders taps by ``at``, so nothing on the
wire changes; what this module decides is *which* earlier instants are safe. Pure functions
over :mod:`app.services.run_fold`, mirrored by the PWA (``lib/runs/backdate.ts``) and the iOS
app (QuickrCore ``RunBackdate``); ``shared/fixtures/run-backdate-vectors.json`` (generated
from this module) is the contract all three check.

- :func:`check_backdate` is the normative guard: folding the local view with the candidate
  leaves every known event with its effect and every segment and pause with its owner.
- :func:`backdate_floor` and :func:`backdate_range` are the conservative bound the sheet
  shows before a time is picked. Every instant in the range passes the check (a property the
  vectors and ``test_run_backdate_vectors.py`` pin).
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from typing import Literal

from app.services.run_fold import MAX_RUN_MS, Event, RunState, Segment, Timer, fold

type BackdateKind = Literal["lap", "next", "pause"]
type CheckFailure = Literal[
    "not_offered", "range", "not_applied", "effect_changed", "segment_owner", "pause_owner"
]

BACKDATE_KINDS: frozenset[str] = frozenset({"lap", "next", "pause"})

# Void reasons that depend on the open segment (lap floor) or the open pause (pause floor) at
# the event's instant: a new boundary before such an event can change its reason (§2.2).
_SEG_VOID = frozenset({"stale", "no_step"})
_PAUSE_VOID = frozenset({"already_paused", "not_paused", "stale"})


@dataclass(frozen=True, slots=True)
class Check:
    """The outcome of :func:`check_backdate`: ``failure`` is None when the tap is allowed;
    ``event_id`` names the event whose effect changed (``effect_changed`` only)."""

    failure: CheckFailure | None
    event_id: str | None = None

    @property
    def ok(self) -> bool:
        return self.failure is None


OK = Check(None)


def offered(kind: BackdateKind, state: RunState) -> bool:
    """§2.1: Lap at… while Lap is the primary action, Next at… while Next is, Pause at… while
    running (``RunPresentation.actions``, timers2.md §10)."""
    if state.status not in ("running", "paused") or state.open is None:
        return False
    match kind:
        case "lap":
            return state.open.kind == "lap" or state.next_step is None
        case "next":
            return state.open.kind == "step" and state.next_step is not None
        case "pause":
            return state.status == "running"


def backdate_floor(
    kind: BackdateKind, state: RunState, events: Sequence[Event], *, alert_floor: int | None = None
) -> int:
    """§2.2: the latest instant a tap of ``kind`` at an earlier instant could change the meaning
    of. ``state`` is the fold of ``events``; ``alert_floor`` (pause only) is the latest instant
    at or before now of the open segment's alerts, which the caller computes from its alert
    planner."""
    by_id = {e.id.lower(): e for e in events}
    floor = state.started_at
    for eid, effect in state.effects.items():
        e = by_id.get(eid)
        if e is None:
            continue
        if _constrains(kind, e, effect.effect, effect.reason, by_id):
            floor = max(floor, e.at)
    if kind == "pause" and alert_floor is not None:
        floor = max(floor, alert_floor)
    return floor


def _constrains(
    kind: BackdateKind, e: Event, effect: str, reason: str | None, by_id: dict[str, Event]
) -> bool:
    if kind in ("lap", "next"):
        if effect == "applied":
            if e.type in ("next", "lap", "skip", "reopen"):
                return True
            if e.type == "remove":  # a removed lap's ghost window ends at the remove
                target = by_id.get((e.target or "").lower())
                return target is not None and target.type == "lap"
            return False
        return e.type in ("next", "lap", "skip") and reason in _SEG_VOID
    if effect == "applied":
        return e.type in ("pause", "resume", "reopen")
    return e.type in ("pause", "resume") and reason in _PAUSE_VOID


def backdate_range(
    kind: BackdateKind,
    state: RunState,
    events: Sequence[Event],
    now: int,
    *,
    alert_floor: int | None = None,
    require_offered: bool = True,
) -> tuple[int, int] | None:
    """§2.2: ``[floor + 1 ms, min(now, start + 7 days)]``, both inclusive, or None when it is
    empty or the kind isn't offered. ``now`` is the stamp a plain tap would get.
    ``require_offered=False`` (MCP, §2.4) only needs the run to be open."""
    if not (offered(kind, state) if require_offered else state.open is not None):
        return None
    lo = backdate_floor(kind, state, events, alert_floor=alert_floor) + 1
    hi = min(now, state.started_at + MAX_RUN_MS)
    return (lo, hi) if lo <= hi else None


def candidate(kind: BackdateKind, event_id: str, at: int, state: RunState) -> Event:
    """The tap a backdated ``kind`` at ``at`` sends: ``seg`` is the open segment's index (§2.3)."""
    seg = None if kind == "pause" or state.open is None else state.open.index
    return Event(id=event_id, type=kind, at=at, seg=seg)


def check_backdate(
    run_id: str,
    timer: Timer,
    events: Sequence[Event],
    tap: Event,
    now: int,
    *,
    alert_floor: int | None = None,
    bounded: bool = True,
    require_offered: bool = True,
) -> Check:
    """§2.2's no-change check of ``tap`` (a ``lap``, ``next`` or ``pause``) against the local
    view ``events`` (in arrival order). Conditions 1 to 6, in order; the first that fails is the
    result. ``bounded=False`` skips condition 2 (the range), so the vectors can show what an
    instant at or below the floor would change: why each floor term is there."""
    kind: BackdateKind = tap.type  # type: ignore[assignment]
    if kind not in BACKDATE_KINDS:
        raise ValueError(f"not a backdatable kind: {tap.type!r}")
    before = fold(run_id, timer, events)
    if not (offered(kind, before) if require_offered else before.open is not None):
        return Check("not_offered")
    if bounded:
        bounds = backdate_range(
            kind, before, events, now, alert_floor=alert_floor, require_offered=require_offered
        )
        if bounds is None or not bounds[0] <= tap.at <= bounds[1]:
            return Check("range")
    after = fold(run_id, timer, [*events, tap])
    effect = after.effects.get(tap.id.lower())
    if effect is None or effect.effect != "applied":
        return Check("not_applied")
    for eid, was in before.effects.items():
        if after.effects.get(eid) != was:
            return Check("effect_changed", eid)
    if not _segments_kept(kind, before, after, tap):
        return Check("segment_owner")
    if after.pauses != before.pauses:
        return Check("pause_owner")
    if after.paused_since != (tap.at if kind == "pause" else before.paused_since):
        return Check("pause_owner")
    return OK


def _bounds(s: Segment) -> tuple[str | None, str | None, int, int]:
    """A closed segment's identity and boundaries, not its paused time (a backdated pause
    changes that on purpose)."""
    return (s.event_id, s.opened_by, s.started_at, s.ended_at)


def _segments_kept(kind: BackdateKind, before: RunState, after: RunState, tap: Event) -> bool:
    """§2.2 condition 5."""
    if before.open is None or after.open is None:
        return False
    old = [_bounds(s) for s in before.segments]
    new = [_bounds(s) for s in after.segments]
    if kind == "pause":
        return new == old and (after.open.index, after.open.started_at) == (
            before.open.index,
            before.open.started_at,
        )
    if len(new) != len(old) + 1 or new[: len(old)] != old:
        return False
    split = after.segments[-1]
    return (
        (split.started_at, split.ended_at) == (before.open.started_at, tap.at)
        and after.open.index == before.open.index + 1
        and after.open.started_at == tap.at
    )
