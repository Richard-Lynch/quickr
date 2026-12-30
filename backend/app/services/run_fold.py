"""The run fold: a run's events in, its state and timing out.

Pure functions (no DB, no clock), mirrored by the PWA (``lib/runs/fold.ts``) and the iOS app
(QuickrCore ``RunFold``): ``shared/fixtures/run-fold-vectors.json`` (generated from this
module) is the contract all three check. The rules are docs/specs/timers.md §4 (the fold)
as changed by docs/specs/timers2.md §3 (fold v4: the version's ``timer`` with its lap types,
``reopen`` and ``remove``, the gap pause, ghost boundaries) and by docs/specs/lap-move.md §3.3
(fold v5: ``move``, pause provenance and pass 3) and by docs/specs/run-epic.md §1 (fold v6: a lap
that names its type, ``mark``, ``exclude``, moves of the start, the stop and a mark, the
automatic stop and the ``reopen`` with ``gap: "active"``), timers.md §2.3 (the ``Timing``
projection and its invariants T1 to T5) and §11.1 (the duration format).

Every instant is an integer count of milliseconds since the Unix epoch, so every duration is
an exact integer difference and segment sums equal the totals exactly (§2.3). Wire strings
are truncated to the millisecond by :func:`parse_instant`, never rounded, and never go
through a float.

- :func:`fold` replays a run's events (in server arrival order) into a :class:`RunState`:
  terminals, reopens and removes by arrival (pass 1), everything else by time (pass 2) with
  the reopened stops and their reopens taking part as gap pause and gap resume roles
  (timers2.md §3.4), then moves by arrival against the folded boundaries (pass 3, lap-move.md
  §3.3), then marks and excludes by arrival against the result (run-epic.md §1.3, §1.4).
  Effects are outputs of one fold only: nothing is retained between folds.
- :func:`project_timing` turns a stopped run's state into the entry's :class:`Timing`, and
  :func:`make_timing` builds one from segment boundaries and pauses (an edit).
  :func:`check_timing` enforces T1 to T5.
- :func:`fmt_duration` is the ``m:ss`` / ``h:mm:ss`` duration format of every client.

Decided outside the fold, by the server (timers.md §3.6, §3.7, §4.4; timers2.md §3.6):
``finish`` (it gets no effect here), the discard of a finishing run, ``finishing`` versus
``stopped`` (the fold says ``stopped``), and the void reasons ``run_edited``,
``entry_deleted`` and ``already_closed`` for events that arrive once the run is edited, its
entry deleted or the run discarded. The server passes that cut-off as ``frozen``: later
arrivals are void and the run isn't refolded past it.
"""

from __future__ import annotations

from collections import deque
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any, Literal

type EventType = Literal[
    "start",
    "next",
    "lap",
    "skip",
    "pause",
    "resume",
    "stop",
    "finish",
    "discard",
    "reopen",
    "remove",
    "move",
    "mark",
    "exclude",
]
type Gap = Literal["pause", "active"]
type VoidReason = Literal[
    "merged",
    "already_closed",
    "run_edited",
    "entry_deleted",
    "before_start",
    "after_stop",
    "too_long",
    "stale",
    "no_step",
    "already_paused",
    "not_paused",
    "reverted",
    "not_stopped",
    "deleted",
    "no_target",
    "out_of_range",
]
type FrozenReason = Literal["run_edited", "entry_deleted", "already_closed"]
type Status = Literal["running", "paused", "stopped", "discarded"]
type SegmentKind = Literal["step", "lap"]
type OpenedBy = Literal["start", "next", "lap", "skip"]

EVENT_TYPES: frozenset[str] = frozenset(
    {
        "start",
        "next",
        "lap",
        "skip",
        "pause",
        "resume",
        "stop",
        "finish",
        "discard",
        "reopen",
        "remove",
        "move",
        "mark",
        "exclude",
    }
)
# lap-move.md §3.3; fold v6 adds the run's start, its terminal stop and a mark (run-epic.md §1.5).
MOVE_TARGET_TYPES: frozenset[str] = frozenset({"next", "lap", "pause", "resume", "mark", "start", "stop"})
MAX_RUN_MS = 7 * 24 * 60 * 60 * 1000  # §5: at most 7 days from started_at
START_MOVE_BACK_MS = 24 * 60 * 60 * 1000  # run-epic.md §1.5: a moved start, at most this before the original
_EPOCH = datetime(1970, 1, 1, tzinfo=UTC)
_MS = timedelta(milliseconds=1)


# --- instants ---------------------------------------------------------------------------


def to_ms(at: datetime) -> int:
    """An aware datetime as epoch milliseconds, truncated (sub-millisecond digits dropped)."""
    if at.tzinfo is None:
        raise ValueError("naive datetime")
    return (at - _EPOCH) // _MS


def parse_instant(text: str) -> int:
    """A wire date-time (sync-protocol.md §1.5) as epoch milliseconds, truncated."""
    return to_ms(datetime.fromisoformat(text))


def from_ms(ms: int) -> datetime:
    return _EPOCH + ms * _MS


def format_instant(ms: int) -> str:
    """Epoch milliseconds as the server writes an instant: UTC, ``Z``, and six fraction
    digits only when the millisecond part isn't zero (pydantic's form)."""
    at = from_ms(ms)
    head = at.strftime("%Y-%m-%dT%H:%M:%S")
    return f"{head}.{at.microsecond:06d}Z" if at.microsecond else f"{head}Z"


# --- inputs and outputs -----------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Step:
    key: str
    label: str


@dataclass(frozen=True, slots=True)
class LapType:
    key: str
    label: str
    target_ms: int | None = None  # run-epic.md §1.7: not a fold input; the timing stats read it


@dataclass(frozen=True, slots=True)
class Timer:
    """What the fold needs of a version's timer (timers2.md §3.1): its steps and lap types.
    Variables and alerts are not fold inputs."""

    steps: Sequence[Step] = ()
    laps: Sequence[LapType] = ()
    auto_end_ms: int | None = None  # run-epic.md §1.6: only :func:`auto_end_at` reads it

    def __post_init__(self) -> None:  # stored as tuples: hashable, and equal whatever was passed
        object.__setattr__(self, "steps", tuple(self.steps))
        object.__setattr__(self, "laps", tuple(self.laps))


@dataclass(frozen=True, slots=True)
class Event:
    """One stored tap. ``at`` is epoch milliseconds; ``seg`` is set for next, lap and skip,
    ``step`` for skip, ``pause_id`` for resume (§3.2), ``target`` for reopen, remove and move
    (timers2.md §3, lap-move.md §3), ``to`` (epoch milliseconds) for move only: the boundary's
    new instant (lap-move.md §3.2). Fold v6 (run-epic.md §1.1): ``lap_type`` for a lap that names
    its type, ``label`` and ``kind`` for a mark, ``excluded`` for an exclude, ``gap`` for a reopen
    (None reads "pause"), ``auto`` for a stop the server made."""

    id: str
    type: EventType
    at: int
    seg: int | None = None
    step: str | None = None
    pause_id: str | None = None
    target: str | None = None
    to: int | None = None
    lap_type: str | None = None
    label: str | None = None
    kind: str | None = None
    excluded: bool | None = None
    gap: Gap | None = None
    auto: bool | None = None


@dataclass(frozen=True, slots=True)
class Frozen:
    """Events from arrival index ``after`` on are void with ``reason`` and not folded."""

    after: int
    reason: FrozenReason


@dataclass(frozen=True, slots=True)
class Effect:
    effect: Literal["applied", "void"]
    reason: VoidReason | None = None


APPLIED = Effect("applied")


@dataclass(frozen=True, slots=True)
class Pause:
    """``id`` is the pause's owner at its end: the ``pause`` event's id, or a gap's stop id (a
    gap pause, or a user pause a gap took over); None on a pre-v2 stored timing and after an
    edit (timers2.md §3.3). ``start_id`` and ``end_id`` are the edges' provenance
    (lap-move.md §3.2, §3.3): the user ``pause`` that began it (None when a gap began it) and
    the user ``resume`` that ended it (None when a gap resume or the stop ended it); both None
    on a pre-v5 stored timing and after an edit. Only an edge with a provenance id is movable."""

    start: int
    end: int
    id: str | None = None
    start_id: str | None = None
    end_id: str | None = None


@dataclass(frozen=True, slots=True)
class Segment:
    """``event_id`` and ``opened_by`` name the event that opened the segment: the start
    (``event_id`` None, ``opened_by`` "start"), a next or a lap. Both None on a pre-v2 stored
    timing and after an edit; ``skip`` never opens a segment and is reserved."""

    kind: SegmentKind
    step: str | None
    label: str
    started_at: int
    ended_at: int
    active_ms: int
    paused_ms: int
    lap_type: str | None = None
    event_id: str | None = None
    opened_by: OpenedBy | None = None
    excluded: bool = False  # run-epic.md §1.4


@dataclass(frozen=True, slots=True)
class OpenSegment:
    """``event_id`` and ``opened_by`` name its opener, as a :class:`Segment`'s do (None and
    "start" for the start's segment)."""

    index: int
    kind: SegmentKind
    step: str | None
    label: str
    started_at: int
    lap_type: str | None = None
    excluded: bool = False
    event_id: str | None = None
    opened_by: OpenedBy | None = None


@dataclass(frozen=True, slots=True)
class Mark:
    """An applied mark (run-epic.md §1.3): its event id, its instant after any move, its label
    and its kind ("mark" when the event carried none)."""

    id: str
    at: int
    label: str | None = None
    kind: str = "mark"


@dataclass(frozen=True, slots=True)
class Cycle:
    """One cycle (run-epic.md §1.6): its 1-based ``number`` and the half-open range
    ``[start, end)`` of indices, into the segments given to :func:`cycles`, of its laps."""

    number: int
    start: int
    end: int


@dataclass(frozen=True, slots=True)
class RunState:
    """The fold's output (§4.3, timers2.md §3.3), plus the run's start and (when stopped) end.

    ``segments``, ``skipped`` and ``pauses`` are the closed ones; an open pause is
    ``paused_since``. ``effects`` maps each event id (lowercase) to its effect; ``finish``
    events are left out (the server decides them). ``terminal_id`` is the applied stop that
    closed the run: None while open, after a reopen, and for a discarded run.
    ``next_lap_type`` is the type of the lap an unnamed ``lap`` tap would open now (None when
    untyped or the run isn't open); ``lap_count`` the closed lap segments. ``marks`` are the applied
    marks, by instant then id. ``last_activity_at`` is the latest instant something happened in
    an open run (run-epic.md §1.6): the open segment's start, the last closed pause's end, the
    last applied reopen's ``at``; None once the run is closed.
    """

    status: Status
    started_at: int
    ended_at: int | None
    open: OpenSegment | None
    next_step: str | None
    paused_since: int | None
    segments: tuple[Segment, ...]
    skipped: tuple[str, ...]
    pauses: tuple[Pause, ...]
    effects: Mapping[str, Effect]
    terminal_id: str | None
    next_lap_type: str | None
    lap_count: int
    marks: tuple[Mark, ...] = ()
    last_activity_at: int | None = None
    auto_ended: bool = False  # the terminal is an automatic stop; projected, not on the wire


@dataclass(frozen=True, slots=True)
class Timing:
    """``entries.timing`` (§2.3). ``terminal_id`` is the applied stop; None on a pre-v2 stored
    timing (an edit keeps it)."""

    started_at: int
    ended_at: int
    active_ms: int
    paused_ms: int
    complete: bool
    edited: bool
    segments: tuple[Segment, ...]
    skipped: tuple[str, ...]
    pauses: tuple[Pause, ...]
    terminal_id: str | None = None
    marks: tuple[Mark, ...] = ()
    auto_ended: bool = False


# --- the fold ---------------------------------------------------------------------------


def lap_typing(n: int, laps: Sequence[LapType]) -> tuple[str | None, str]:
    """The lap type key and label of the ``n``-th lap segment (1-based) of a run where no lap
    names its type: laps cycle through the lap types in order with a per-type ordinal
    (timers2.md §3.2); with no lap types, ``(None, "Lap n")``. The fold itself walks the laps
    with :class:`_LapWalk` (run-epic.md §1.2), which gives the same for such a run."""
    if not laps:
        return None, f"Lap {n}"
    lap_type = laps[(n - 1) % len(laps)]
    return lap_type.key, f"{lap_type.label} {(n - 1) // len(laps) + 1}"


def lap_label(n: int, laps: Sequence[LapType] = ()) -> str:
    return lap_typing(n, laps)[1]


class _LapWalk:
    """The lap segments' types and labels, walked in time order (run-epic.md §1.2): a lap whose
    opener names one of the timer's lap types has it (an unknown key reads as none named); else
    it takes the type after the previous lap's, wrapping, and the first lap the first type. The
    label is the type's label and how many laps of that type there are so far. With no lap types
    every lap has no type and reads "Lap n"."""

    def __init__(self, laps: Sequence[LapType]) -> None:
        self.laps = laps
        self.index = {t.key: i for i, t in enumerate(laps)}
        self.counts = [0] * len(laps)
        self.previous: int | None = None
        self.n = 0

    def peek(self, named: str | None = None) -> int | None:
        """The index of the type the next lap takes; None with no lap types."""
        if not self.laps:
            return None
        if named is not None and named in self.index:
            return self.index[named]
        return 0 if self.previous is None else (self.previous + 1) % len(self.laps)

    def take(self, named: str | None = None) -> tuple[str | None, str]:
        self.n += 1
        i = self.peek(named)
        if i is None:
            return None, f"Lap {self.n}"
        self.previous = i
        self.counts[i] += 1
        return self.laps[i].key, f"{self.laps[i].label} {self.counts[i]}"

    def next_key(self) -> str | None:
        i = self.peek()
        return None if i is None else self.laps[i].key


def fold(run_id: str, timer: Timer, events: Sequence[Event], *, frozen: Frozen | None = None) -> RunState:
    """Replay ``events`` (in arrival order) of run ``run_id`` over its version's ``timer``.

    The run's own start (the event whose id is ``run_id``) must be among them. A stop
    before the start or more than 7 days after it is void (``before_start``,
    ``too_long``) and doesn't close the run: the server refuses such a stop and never
    stores it (§3.5, §5), so only a client's queued one can reach the fold.
    """
    run_id = run_id.lower()
    start = next((e for e in events if e.id.lower() == run_id and e.type == "start"), None)
    if start is None:
        raise ValueError("the run's start event is missing")
    effects: dict[str, Effect] = {}
    arrival = _arrival_pass(run_id, start, events, frozen, effects)
    terminal = arrival.terminal

    clock = _Clock(timer, start.at, arrival.removed)
    end = terminal.at if terminal is not None else None
    items: list[Event | _Role] = [*arrival.accepted, *arrival.gaps()]
    for item in sorted(items, key=_time_order(arrival.accepted)):
        if isinstance(item, _Role):  # never recorded; skipped outside the run
            if item.at >= start.at and (end is None or item.at <= end):
                clock.role(item)
            continue
        if item.at < start.at:
            reason: VoidReason | None = "before_start"
        elif end is not None and item.at > end:
            reason = "after_stop"
        elif item.at > start.at + MAX_RUN_MS:
            reason = "too_long"
        else:
            reason = clock.apply(item)
        effects[item.id.lower()] = APPLIED if reason is None else Effect("void", reason)

    stop: Event | None = terminal if terminal is not None and terminal.type == "stop" else None
    stop_ended_pause = stop is not None and clock.paused_since is not None
    if stop is not None:
        clock.end_pause(stop.at)  # stop while paused ends the pause (end_by stop: not movable)
    walls = [
        (s.at, r.at)
        for s, r in arrival.roles
        if s.id.lower() not in arrival.removed and s.at >= start.at and (end is None or s.at <= end)
    ]
    # Pass 3 (lap-move.md §3.3, run-epic.md §1.5): the start and the stop may move too.
    started_at, stopped_at = clock.retime(start.at, arrival, walls, stop, stop_ended_pause, effects)
    marks = _judge_marks(arrival, clock.mark_at, started_at, stopped_at, effects)
    return clock.state(run_id, started_at, stopped_at, terminal, arrival, marks, effects)


def _judge_marks(
    arrival: _Arrival,
    mark_at: Mapping[str, int],
    started_at: int,
    stopped_at: int | None,
    effects: dict[str, Effect],
) -> tuple[Mark, ...]:
    """After pass 3 (run-epic.md §1.3): each mark in arrival order against the run's final start
    and end and its own instant after any move. The applied ones, by instant then id."""
    out: list[Mark] = []
    for e in arrival.marks:
        eid = e.id.lower()
        at = mark_at.get(eid, e.at)
        reason: VoidReason | None = None
        if eid in arrival.removed:
            reason = "deleted"
        elif at < started_at:
            reason = "before_start"
        elif stopped_at is not None and at > stopped_at:
            reason = "after_stop"
        elif at > started_at + MAX_RUN_MS:
            reason = "too_long"
        else:
            out.append(Mark(eid, at, e.label, e.kind or "mark"))
        effects[eid] = APPLIED if reason is None else Effect("void", reason)
    return tuple(sorted(out, key=lambda m: (m.at, m.id)))


@dataclass(frozen=True, slots=True)
class _Role:
    """A reopened stop's gap pause (id = the stop's) or a reopen's gap resume (id = the
    reopen's) in pass 2 (timers2.md §3.4)."""

    kind: Literal["gap_pause", "gap_resume"]
    at: int
    id: str


class _Arrival:
    """Pass 1's state and outcome (§4.2, timers2.md §3.4): the terminal, the events left for
    pass 2, every applied (stop, reopen) role pair and the removed targets. Fold v6
    (run-epic.md §1.3, §1.4, §1.6): the marks and excludes to judge after pass 3, and the
    applied (stop, reopen) pairs whose reopen has ``gap: "active"``, which are no role."""

    def __init__(self, run_id: str, start: Event, effects: dict[str, Effect]) -> None:
        self.run_id = run_id
        self.start = start
        self.effects = effects
        self.seen: dict[str, Event] = {}  # the first occurrence of each id
        self.terminal: Event | None = None
        self.accepted: list[Event] = []
        self.open_reopen: tuple[Event, Event] | None = (
            None  # the (stop, reopen) that cleared the CURRENT terminal
        )
        self.roles: list[tuple[Event, Event]] = []
        self.active: list[tuple[Event, Event]] = []  # reopened with gap "active": no gap pause, no wall
        self.marks: list[Event] = []  # in arrival order, judged after pass 3
        self.excludes: list[Event] = []  # those whose target was seen first, in arrival order
        self.removed: dict[str, Event] = {}  # target id (lowercase) -> the remove that applied
        self.moves: list[Event] = []  # moves whose target was seen first, in arrival order (pass 3)

    def gaps(self) -> list[_Role]:
        return [
            _Role("gap_pause", s.at, s.id.lower()) for s, _ in self.roles if s.id.lower() not in self.removed
        ] + [_Role("gap_resume", r.at, r.id.lower()) for _, r in self.roles]

    def stop(self, e: Event) -> VoidReason | None:
        # An out-of-range stop is never a terminal, whenever it arrives (the server refuses it).
        if e.at < self.start.at:
            return "before_start"
        if e.at > self.start.at + MAX_RUN_MS:
            return "too_long"
        if self.terminal is not None:
            return "already_closed"
        self.terminal, self.open_reopen = e, None  # a new terminal ends the reopen transaction
        return None

    def discard(self, e: Event) -> VoidReason | None:
        if self.terminal is not None:
            return "already_closed"
        if self.open_reopen is None:
            self.terminal = e
            return None
        stop, reopen = self.open_reopen  # the terminal was cleared by a reopen: revert (OQ-2)
        self.open_reopen = None
        self.effects[reopen.id.lower()] = Effect("void", "reverted")
        self.terminal = stop
        if (stop, reopen) in self.active:
            self.active.remove((stop, reopen))
            return None  # no gap pause to restore
        self.roles.remove((stop, reopen))
        if stop.id.lower() in self.removed:  # the gap pause had been removed: a terminal again
            self.effects[stop.id.lower()] = APPLIED
            self.effects[self.removed.pop(stop.id.lower()).id.lower()] = Effect("void", "no_target")
        return None  # the discard closed what the reopen opened

    def reopen(self, e: Event) -> VoidReason | None:
        target = (e.target or "").lower()
        t = self.seen.get(target)
        if t is None or t.type != "stop":
            return "no_target"
        if self.terminal is not None and self.terminal.type == "discard":
            return "already_closed"
        if self.terminal is None or self.terminal.id.lower() != target:
            return "not_stopped"  # not the current terminal
        if e.at <= t.at:
            return "stale"
        if e.at > self.start.at + MAX_RUN_MS:
            return "too_long"
        self.open_reopen = (t, e)
        # run-epic.md §1.6: with gap "active" the pair is no gap pause and no wall, so the time
        # between the stop and the reopen is the open segment's own.
        (self.active if e.gap == "active" else self.roles).append((t, e))
        self.terminal = None
        return None

    def last_reopen_at(self) -> int | None:
        """The ``at`` of the last applied reopen, by arrival (run-epic.md §1.6,
        ``last_activity_at``): the one the run is open by. A later stop ends it and a discard
        reverts it, so an earlier reopen never counts again, whatever its ``at``."""
        return None if self.open_reopen is None else self.open_reopen[1].at

    def remove(self, e: Event) -> VoidReason | None:
        """Eligibility is by type and identity only: a pause, a lap, a mark (run-epic.md §1.3) or
        a reopened stop, not yet removed, with ``e.at`` after it; there is no 7-day bound."""
        target = (e.target or "").lower()
        t = self.seen.get(target)
        if t is None or target in self.removed or e.at <= t.at:
            return "no_target"
        if t.type == "stop":
            if not any(s.id.lower() == target for s, _ in self.roles):
                return "no_target"
            self.effects[target] = Effect("void", "deleted")  # the gap pause goes; its reopen stays applied
        elif t.type not in ("pause", "lap", "mark"):
            return "no_target"
        self.removed[target] = e
        return None

    def exclude(self, e: Event) -> VoidReason | None:
        """run-epic.md §1.4, pass 1: the target must have arrived before it and be a start, a next
        or a lap; else ``no_target``, for good. An eligible one is judged after pass 3."""
        if e.excluded is None:
            raise ValueError("an exclude needs `excluded`")
        t = self.seen.get((e.target or "").lower())
        if t is None or t.type not in ("start", "next", "lap"):
            return "no_target"
        self.excludes.append(e)
        return None

    def move(self, e: Event) -> VoidReason | None:
        """lap-move.md §3.3, pass 1: the target must have arrived BEFORE the move and be a
        next, lap, pause or resume, or (run-epic.md §1.5) a mark, a stop or the run's own start
        (never another move, a merged start or a skip); else ``no_target``, for good. An eligible
        move is judged in pass 3."""
        if e.to is None:
            raise ValueError("a move needs `to`")
        target = (e.target or "").lower()
        t = self.seen.get(target)
        if t is None or t.type not in MOVE_TARGET_TYPES or (t.type == "start" and target != self.run_id):
            return "no_target"
        self.moves.append(e)
        return None


def _arrival_pass(
    run_id: str, start: Event, events: Sequence[Event], frozen: Frozen | None, effects: dict[str, Effect]
) -> _Arrival:
    """Pass 1, arrival order: duplicates, starts, the frozen cut-off, terminals, reopens (and
    their revert by a discard), removes, and the targets of moves and excludes. Records their
    effects (an eligible move's in pass 3; a mark's and an eligible exclude's after it)."""
    st = _Arrival(run_id, start, effects)
    for i, e in enumerate(events):
        if e.type not in EVENT_TYPES:
            raise ValueError(f"unknown event type {e.type!r}")
        eid = e.id.lower()
        if eid in st.seen:
            continue
        st.seen[eid] = e
        if e.type == "finish":
            continue
        reason: VoidReason | None
        if frozen is not None and i >= frozen.after:
            reason = frozen.reason
        elif e.type == "start":
            reason = None if eid == run_id else "merged"
        elif e.type == "stop":
            reason = st.stop(e)
        elif e.type == "discard":
            reason = st.discard(e)
        elif e.type == "reopen":
            reason = st.reopen(e)
        elif e.type == "remove":
            reason = st.remove(e)
        elif e.type == "move":
            reason = st.move(e)
            if reason is None:
                continue  # its effect is pass 3's
        elif e.type == "mark":
            st.marks.append(e)
            continue  # judged after pass 3 (run-epic.md §1.3)
        elif e.type == "exclude":
            reason = st.exclude(e)
            if reason is None:
                continue  # judged after pass 3 (run-epic.md §1.4)
        else:
            st.accepted.append(e)  # next, lap, skip, pause, resume
            continue
        effects[eid] = APPLIED if reason is None else Effect("void", reason)
    return st


def _time_order(accepted: Sequence[Event]) -> Callable[[Event | _Role], tuple[int, int, str, int, str]]:
    """Pass 2's order ``(at, rank, id)``: at equal ``at`` a gap pause (rank 0) comes before
    every user event (rank 1) and a gap resume (rank 2) after them; user events by lowercase
    id, except that a resume at the same instant as the pause it names comes right after that
    pause (several such resumes by lowercase id)."""
    pauses = {e.id.lower(): e.at for e in accepted if e.type == "pause"}

    def key(x: Event | _Role) -> tuple[int, int, str, int, str]:
        if isinstance(x, _Role):
            return (x.at, 0 if x.kind == "gap_pause" else 2, x.id, 0, "")
        named = (x.pause_id or "").lower()
        if x.type == "resume" and pauses.get(named) == x.at:
            return (x.at, 1, named, 1, x.id.lower())
        return (x.at, 1, x.id.lower(), 0, "")

    return key


@dataclass(frozen=True, slots=True)
class _Closed:
    step: Step | None  # None: a lap
    started_at: int
    ended_at: int
    event_id: str | None
    opened_by: OpenedBy | None
    named: str | None = None  # the lap type its opener named (run-epic.md §1.2)


class _Clock:
    """Pass 2's state: the open segment, the steps still to come, what has closed, the open
    pause and its owner, and the ghost boundaries of removed laps."""

    def __init__(self, timer: Timer, started_at: int, removed: Mapping[str, Event]) -> None:
        self.timer = timer
        self.pending: deque[Step] = deque(timer.steps)
        self.open_step: Step | None = self.pending.popleft() if self.pending else None  # None: a lap
        self.open_start = started_at
        self.open_event: tuple[str | None, OpenedBy | None] = (None, "start")
        self.open_named: str | None = None  # the lap type the open segment's opener named
        self.mark_at: dict[str, int] = {}  # each moved mark's instant (pass 3)
        self.closed: list[_Closed] = []
        self.skipped: list[str] = []
        self.pauses: list[Pause] = []
        self.paused_since: int | None = None
        self.pause_id: str | None = None
        self.start_id: str | None = None  # the open pause's start provenance: its user pause, or None (a gap)
        self.removed = removed
        self.ghosts: list[tuple[int, int]] = []  # (lap.at, remove.at) of removed lap boundaries

    def pop(self) -> Step | None:
        """The next step, or a lap once the steps run out."""
        return self.pending.popleft() if self.pending else None

    def expected_seg(self, at: int) -> int:
        """§3.5: the closed segments plus the removed boundaries a device tapping at ``at``
        still saw (removed later than ``at``)."""
        return len(self.closed) + sum(1 for lap_at, removed_at in self.ghosts if lap_at < at < removed_at)

    def close(
        self,
        at: int,
        then: Step | None,
        event_id: str | None,
        opened_by: OpenedBy | None,
        named: str | None = None,
    ) -> None:
        self.closed.append(_Closed(self.open_step, self.open_start, at, *self.open_event, self.open_named))
        self.open_step, self.open_start, self.open_event = then, at, (event_id, opened_by)
        self.open_named = named

    def end_pause(self, at: int, end_id: str | None = None) -> None:
        """Close the open pause at ``at``; ``end_id`` is the user resume that ended it (None: a
        gap resume or the stop)."""
        if self.paused_since is not None:
            self.pauses.append(Pause(self.paused_since, at, self.pause_id, self.start_id, end_id))
            self.paused_since = self.pause_id = self.start_id = None

    def role(self, role: _Role) -> None:
        """A gap pause or gap resume in range (timers2.md §3.4)."""
        if role.kind == "gap_pause":
            if self.paused_since is None:
                self.paused_since, self.start_id = role.at, None  # a gap began it
            self.pause_id = (
                role.id
            )  # the gap OWNS the open pause (its start_id stays): a user resume inside it is stale
        else:
            self.end_pause(role.at)  # ends WHATEVER pause is open

    def apply(self, e: Event) -> VoidReason | None:
        """Apply one in-range event; its void reason, or None when it applied."""
        eid = e.id.lower()
        if eid in self.removed:  # a deleted boundary or pause
            if e.type == "lap" and e.seg == self.expected_seg(e.at):
                self.ghosts.append((e.at, self.removed[eid].at))
            return "deleted"
        if e.type in ("next", "lap", "skip") and e.seg != self.expected_seg(e.at):
            return "stale"
        match e.type:
            case "next":
                self.close(e.at, self.pop(), eid, "next")
            case "lap":
                self.close(e.at, None, eid, "lap", e.lap_type)
            case "skip":
                return self.skip(e.step)
            case "pause":
                if self.paused_since is not None:
                    return "already_paused"
                self.paused_since, self.pause_id, self.start_id = e.at, eid, eid
            case "resume":
                named = (e.pause_id or "").lower()
                if named in self.removed:
                    return "deleted"
                if self.paused_since is None:
                    return "not_paused"
                if named != self.pause_id:
                    return "stale"  # it ends an older pause, or one the gap took over
                self.end_pause(e.at, eid)
            case _:  # start, stop, discard, finish, reopen, remove, move, mark and exclude never reach pass 2
                raise AssertionError(e.type)
        return None

    def skip(self, step: str | None) -> VoidReason | None:
        if self.open_step is not None:
            if step != self.open_step.key:
                return "stale"
            self.skipped.append(self.open_step.key)
            self.open_step = self.pop()  # relabel the open segment: no time moves
            return None
        if not self.pending:
            return "no_step"
        if step != self.pending[0].key:
            return "stale"
        self.skipped.append(self.pending.popleft().key)
        return None

    def retime(
        self,
        started_at: int,
        arrival: _Arrival,
        walls: Sequence[tuple[int, int]],
        stop: Event | None,
        stop_ended_pause: bool,
        effects: dict[str, Effect],
    ) -> tuple[int, int | None]:
        """Pass 3 (lap-move.md §3.3, run-epic.md §1.5): judge each move in arrival order against
        the current instants and retime the boundary, pause edge, start, stop or mark it names,
        then rebuild the segments and pauses from the final instants. Runs after pass 2 (and the
        stop's end of an open pause) and before the terminal closes the open segment. Returns the
        run's start and (when stopped) its end, after any move."""
        stopped_at = None if stop is None else stop.at
        if not arrival.moves:
            return started_at, stopped_at
        r = _Retime(self, started_at, walls, stop, stop_ended_pause, arrival.marks)
        for m in arrival.moves:
            effects[m.id.lower()] = r.move(m, arrival.seen, self.removed)
        # Rebuild every segment and pause from the final instants.
        b = r.b
        self.closed = [
            _Closed(c.step, r.b_0 if k == 0 else b[k - 1], b[k], c.event_id, c.opened_by, c.named)
            for k, c in enumerate(self.closed)
        ]
        self.open_start = b[-1] if b else r.b_0
        self.pauses = [
            Pause(p_start, p_end, p.id, p.start_id, p.end_id)
            for p, (p_start, p_end) in zip(self.pauses, r.edges, strict=False)
            if p_end is not None
        ]
        if self.paused_since is not None:
            self.paused_since = r.edges[-1][0]
        self.mark_at = r.mark_at
        return r.b_0, None if stop is None else int(r.b_end)

    def state(
        self,
        run_id: str,
        started_at: int,
        stopped_at: int | None,
        terminal: Event | None,
        arrival: _Arrival,
        marks: tuple[Mark, ...],
        effects: dict[str, Effect],
    ) -> RunState:
        """``started_at`` and ``stopped_at`` are the run's start and its terminal stop's instant
        after any move (pass 3)."""
        status: Status
        terminal_id: str | None = None
        auto_ended = False
        if terminal is not None and terminal.type == "stop":
            assert stopped_at is not None
            self.close(stopped_at, None, None, None)
            status, terminal_id = "stopped", terminal.id.lower()
            auto_ended = bool(terminal.auto)
        elif terminal is not None:
            status, self.paused_since, self.pause_id, self.start_id = "discarded", None, None, None
        else:
            status = "paused" if self.paused_since is not None else "running"
        is_open = status in ("running", "paused")

        # run-epic.md §1.4: each exclude in arrival order; the last applied one of a target wins.
        # A segment is known by its opener: the run id for the start's.
        openers = {c.event_id or run_id for c in self.closed}
        if is_open:
            openers.add(self.open_event[0] or run_id)
        flags: dict[str, bool] = {}
        for x in arrival.excludes:
            target = (x.target or "").lower()
            if target in self.removed:
                effects[x.id.lower()] = Effect("void", "deleted")
            elif target not in openers:
                effects[x.id.lower()] = Effect("void", "no_target")  # a stale tap opened nothing
            else:
                flags[target] = bool(x.excluded)
                effects[x.id.lower()] = APPLIED
        if auto_ended:  # the segment an automatic stop closed is excluded unless a flag says otherwise (§1.6)
            flags.setdefault(self.closed[-1].event_id or run_id, True)

        walk = _LapWalk(self.timer.laps)
        segments = _segments(
            self.closed,
            self.pauses,
            walk,
            open_pause=self.paused_since,
            excluded=[flags.get(c.event_id or run_id, False) for c in self.closed],
        )
        lap_count = sum(s.kind == "lap" for s in segments)
        open_seg: OpenSegment | None = None
        next_lap_type: str | None = None
        last_activity_at: int | None = None
        if is_open:
            step = self.open_step
            lap_type, label = walk.take(self.open_named) if step is None else (None, step.label)
            open_seg = OpenSegment(
                index=len(self.closed),
                kind="lap" if step is None else "step",
                step=None if step is None else step.key,
                label=label,
                started_at=self.open_start,
                lap_type=lap_type,
                excluded=flags.get(self.open_event[0] or run_id, False),
                event_id=self.open_event[0],
                opened_by=self.open_event[1],
            )
            next_lap_type = walk.next_key()  # the lap an unnamed `lap` tap would open now
            reopened = arrival.last_reopen_at()
            last_activity_at = max(
                [self.open_start, *(p.end for p in self.pauses), *([] if reopened is None else [reopened])]
            )
        return RunState(
            status=status,
            started_at=started_at,
            ended_at=stopped_at if status == "stopped" else None,
            open=open_seg,
            next_step=self.pending[0].key if open_seg is not None and self.pending else None,
            paused_since=self.paused_since,
            segments=tuple(segments),
            skipped=tuple(self.skipped),
            pauses=tuple(self.pauses),
            effects=dict(effects),
            terminal_id=terminal_id,
            next_lap_type=next_lap_type,
            lap_count=lap_count,
            marks=marks,
            last_activity_at=last_activity_at,
            auto_ended=auto_ended,
        )


type _Mark = tuple[Literal["b", "start", "end"], int]
_INF = float("inf")


class _Retime:
    """Pass 3's instants (lap-move.md §3.3). ``b[i]`` is boundary ``b_{i+1}``, the opener of
    segment ``i + 1`` (the closed segments', then the open one's); ``edges[j]`` is folded pause
    ``P_j``'s ``[start, end]`` in time order, gap pauses included, the open one last with end
    None. ``walls`` are the in-range gaps ``(S.at, R.at)`` whose gap pause isn't removed;
    ``b_end`` is the terminal stop's instant (unbounded otherwise). Fold v6 (run-epic.md §1.5):
    ``b_0`` and ``b_end`` move too, and so does each mark's instant (``mark_at``)."""

    def __init__(
        self,
        clock: _Clock,
        started_at: int,
        walls: Sequence[tuple[int, int]],
        stop: Event | None,
        stop_ended_pause: bool,
        marks: Sequence[Event],
    ) -> None:
        self.original_start = started_at
        self.b_0 = started_at
        self.b_end: float = _INF if stop is None else stop.at
        self.terminal_id = None if stop is None else stop.id.lower()
        # The pause the terminal stop ended (a run stopped while paused): its end IS the stop.
        self.stop_pause = len(clock.pauses) - 1 if stop_ended_pause else None
        self.mark_at = {e.id.lower(): e.at for e in marks}
        self.walls = walls
        has_open = bool(clock.closed)  # with no closed segment, the open one is segment 0 (the start's)
        self.b = [c.started_at for c in clock.closed[1:]] + ([clock.open_start] if has_open else [])
        b_ids = [c.event_id for c in clock.closed[1:]] + ([clock.open_event[0]] if has_open else [])
        self.edges: list[tuple[int, int | None]] = [(p.start, p.end) for p in clock.pauses]
        if clock.paused_since is not None:
            self.edges.append((clock.paused_since, None))
        # target id -> what a move of it retimes. By provenance only, never by owner (Pause.id).
        self.movable: dict[str, _Mark] = {}
        for i, event_id in enumerate(b_ids):
            if event_id is not None:
                self.movable[event_id] = ("b", i)
        for j, p in enumerate(clock.pauses):
            if p.start_id is not None:
                self.movable[p.start_id] = ("start", j)
            if p.end_id is not None:
                self.movable[p.end_id] = ("end", j)
        if clock.paused_since is not None and clock.start_id is not None:
            self.movable[clock.start_id] = ("start", len(clock.pauses))

    def wall_lo(self, x: int) -> float:
        """Every gap is a wall: its S.at when ``x`` is in it (S.at <= x <= R.at), its R.at when
        it lies before ``x``; the nearest one below."""
        return max((s if s <= x <= r else r if r < x else -_INF for s, r in self.walls), default=-_INF)

    def wall_hi(self, x: int) -> float:
        return min((r if s <= x <= r else s if s > x else _INF for s, r in self.walls), default=_INF)

    def window(self, mark: _Mark) -> tuple[float, float]:
        """The open interval ``(lo, hi)`` a move of this boundary or edge must land in."""
        kind, k = mark
        b, edges = self.b, self.edges
        if kind == "b":
            x = b[k]
            lo = max(b[k - 1] if k > 0 else self.b_0, self.wall_lo(x))
            return lo, min(b[k + 1] if k + 1 < len(b) else self.b_end, self.wall_hi(x))
        start, end = edges[k]
        if kind == "start":
            previous_end = edges[k - 1][1] if k > 0 else None
            lo = max(self.b_0, -_INF if previous_end is None else previous_end, self.wall_lo(start))
            return lo, min(_INF if end is None else end, self.b_end, self.wall_hi(start))
        assert end is not None  # an open pause has no end to move
        next_start = edges[k + 1][0] if k + 1 < len(edges) else _INF
        return max(start, self.wall_lo(end)), min(next_start, self.b_end, self.wall_hi(end))

    def move(self, m: Event, seen: Mapping[str, Event], removed: Mapping[str, Event]) -> Effect:
        """Judge one move against the current instants; retime its target when it applies."""
        target = (m.target or "").lower()
        t = seen[target]
        if target in removed or (t.type == "resume" and (t.pause_id or "").lower() in removed):
            return Effect("void", "deleted")
        to = m.to
        assert to is not None  # pass 1 refuses a move without one
        if t.type in ("start", "stop", "mark"):  # run-epic.md §1.5, §1.3
            if t.type == "start":
                reason = self.move_start(to, m.at)
            elif t.type == "stop":
                reason = self.move_stop(target, to, m.at)
            else:
                reason = self.move_mark(target, to, m.at)
            return APPLIED if reason is None else Effect("void", reason)
        mark = self.movable.get(target)
        if mark is None:  # a stale or void tap, a resume that ended nothing, a gap's edge
            return Effect("void", "no_target")
        lo, hi = self.window(mark)
        # A boundary is moved to strictly before 7 days after the start event (§5 `too_long`,
        # run-epic.md §1.6). Exactly 7 days is refused too: the latest stop, the automatic one
        # included, is at that instant, and a move's window is strict, so a boundary moved there
        # would go `out_of_range` on the fold after the stop.
        if not lo < to < hi or to > m.at or to >= self.original_start + MAX_RUN_MS:
            return Effect("void", "out_of_range")
        kind, k = mark
        if kind == "b":
            self.b[k] = to
        elif kind == "start":
            self.edges[k] = (to, self.edges[k][1])
        else:
            self.edges[k] = (self.edges[k][0], to)
        return APPLIED

    def move_start(self, to: int, moved_at: int) -> VoidReason | None:
        """run-epic.md §1.5: the start, to after the original start less 24 hours and before the
        first boundary, the first pause, the first gap, the end and the move's own stamp; the run
        stays within 7 days."""
        hi = min(
            self.b[0] if self.b else _INF,
            self.edges[0][0] if self.edges else _INF,
            min((s for s, _ in self.walls), default=_INF),
            self.b_end,
            moved_at,
        )
        if not self.original_start - START_MOVE_BACK_MS < to < hi:
            return "out_of_range"
        if self.b_end != _INF and self.b_end - to > MAX_RUN_MS:
            return "out_of_range"
        self.b_0 = to
        return None

    def move_stop(self, target: str, to: int, moved_at: int) -> VoidReason | None:
        """run-epic.md §1.5: the current terminal stop only (a reopened stop is a gap edge), to
        after the last boundary, the last pause and the last gap and before the move's own stamp;
        the run stays within 7 days. The pause that stop ended ends with it: its start is the
        bound, and its end follows."""
        if target != self.terminal_id:
            return "no_target"
        lo: float = self.b[-1] if self.b else self.b_0
        if self.edges:
            start, end = self.edges[-1]
            last = len(self.edges) - 1 == self.stop_pause
            lo = max(lo, start if last or end is None else end)
        lo = max(lo, max((r for _, r in self.walls), default=-_INF))
        if not lo < to < moved_at or to - self.b_0 > MAX_RUN_MS:
            return "out_of_range"
        self.b_end = to
        if self.stop_pause is not None:
            self.edges[self.stop_pause] = (self.edges[self.stop_pause][0], to)
        return None

    def move_mark(self, target: str, to: int, moved_at: int) -> VoidReason | None:
        """run-epic.md §1.3: a mark, to inside the run and before the move's own stamp. Gaps are
        no walls for a mark."""
        if not self.b_0 < to < min(self.b_end, moved_at):
            return "out_of_range"
        self.mark_at[target] = to
        return None


def _overlap(start: int, end: int, pauses: Sequence[Pause], open_pause: int | None = None) -> int:
    """How much of ``[start, end)`` the pauses cover; ``open_pause`` is the start of a pause
    not resumed yet, which covers up to ``end``."""
    paused = sum(max(0, min(end, p.end) - max(start, p.start)) for p in pauses)
    return paused if open_pause is None else paused + max(0, end - max(start, open_pause))


def _segments(
    closed: Sequence[_Closed],
    pauses: Sequence[Pause],
    walk: _LapWalk,
    *,
    open_pause: int | None = None,
    excluded: Sequence[bool] = (),
) -> list[Segment]:
    """Closed segments with their labels and lap types (``walk``, run-epic.md §1.2) and their
    ``excluded`` flags (one per segment; none given: all false). Pauses stay whole; each
    segment's paused_ms is its overlap with them (T5)."""
    out: list[Segment] = []
    for i, c in enumerate(closed):
        if c.step is None:
            lap_type, label = walk.take(c.named)
        else:
            lap_type, label = None, c.step.label
        paused = _overlap(c.started_at, c.ended_at, pauses, open_pause)
        out.append(
            Segment(
                kind="lap" if c.step is None else "step",
                step=None if c.step is None else c.step.key,
                label=label,
                started_at=c.started_at,
                ended_at=c.ended_at,
                active_ms=c.ended_at - c.started_at - paused,
                paused_ms=paused,
                lap_type=lap_type,
                event_id=c.event_id,
                opened_by=c.opened_by,
                excluded=excluded[i] if i < len(excluded) else False,
            )
        )
    return out


# --- cycles and auto-end (run-epic.md §1.6) ----------------------------------------------


def cycles(segments: Sequence[Segment | OpenSegment], laps: Sequence[LapType]) -> list[Cycle]:
    """The cycles of ``segments`` (in time order; the open segment may be appended): a new cycle
    starts at every lap whose type is the timer's first lap type, and at the first lap. Steps
    belong to no cycle. With fewer than two lap types there are no cycles."""
    if len(laps) < 2:
        return []
    first = laps[0].key
    starts = [
        i
        for i, s in enumerate(segments)
        if s.kind == "lap" and (s.lap_type == first or not any(p.kind == "lap" for p in segments[:i]))
    ]
    if not starts:  # steps only, or nothing
        return []
    ends = [*starts[1:], len(segments)]
    return [Cycle(n + 1, start, end) for n, (start, end) in enumerate(zip(starts, ends, strict=True))]


def auto_end_at(state: RunState, timer: Timer) -> int | None:
    """The instant a running run becomes due for its automatic end: ``last_activity_at`` plus
    the timer's ``auto_end_ms``. None when the timer has none, and when the run is paused or
    closed (a paused run is never due)."""
    if timer.auto_end_ms is None or state.status != "running" or state.last_activity_at is None:
        return None
    return state.last_activity_at + timer.auto_end_ms


# --- timing -----------------------------------------------------------------------------


def make_timing(
    started_at: int,
    parts: Sequence[tuple[Step | None, int]],
    skipped: Sequence[str],
    pauses: Sequence[Pause],
    *,
    timer: Timer,
    edited: bool = False,
    terminal_id: str | None = None,
    lap_types: Sequence[str | None] = (),
    excluded: Sequence[bool] = (),
    marks: Sequence[Mark] = (),
) -> Timing:
    """A ``Timing`` from its boundaries: ``parts`` is each segment's step (None for a lap)
    and end, in order; the last end is the run's end. ``timer`` is the run version's: its
    steps for ``complete`` (:func:`is_complete`), its lap types for the laps' labels. A timing
    built this way is an edit's (timers2.md §3.3): its segments and pauses carry no event ids,
    and ``terminal_id`` is whatever the caller keeps. Fold v6 (run-epic.md §1.2 to §1.4):
    ``lap_types`` is the type each segment names (None, or none given: by rotation) and
    ``excluded`` each segment's flag, both by position; of ``marks``, those inside the new range
    are kept. ``auto_ended`` is false: an edit owns the times."""
    if not parts:
        raise ValueError("a timing has at least one segment")
    closed: list[_Closed] = []
    previous = started_at
    for i, (step, ended_at) in enumerate(parts):
        named = lap_types[i] if i < len(lap_types) else None
        closed.append(_Closed(step, previous, ended_at, None, None, named))
        previous = ended_at
    plain = [Pause(p.start, p.end) for p in pauses]
    segments = _segments(closed, plain, _LapWalk(timer.laps), excluded=excluded)
    paused = sum(p.end - p.start for p in plain)
    return Timing(
        started_at=started_at,
        ended_at=previous,
        active_ms=previous - started_at - paused,
        paused_ms=paused,
        complete=is_complete(timer.steps, segments, skipped),
        edited=edited,
        segments=tuple(segments),
        skipped=tuple(skipped),
        pauses=tuple(plain),
        terminal_id=terminal_id,
        marks=tuple(sorted((m for m in marks if started_at <= m.at <= previous), key=lambda m: (m.at, m.id))),
    )


def is_complete(steps: Sequence[Step], segments: Sequence[Segment], skipped: Sequence[str]) -> bool:
    """§9.1: the version has no steps, or every one of its steps has a segment and none was
    skipped. A run stopped before it reached its last step is not complete."""
    done = {s.step for s in segments}
    return not skipped and all(step.key in done for step in steps)


def project_timing(state: RunState, timer: Timer) -> Timing:
    """A stopped run's ``Timing``: exactly its fold state (§4.3). ``timer`` is the run
    version's, the one it was folded over."""
    if state.status != "stopped" or state.ended_at is None:
        raise ValueError("only a stopped run has a timing")
    paused = sum(p.end - p.start for p in state.pauses)
    return Timing(
        started_at=state.started_at,
        ended_at=state.ended_at,
        active_ms=state.ended_at - state.started_at - paused,
        paused_ms=paused,
        complete=is_complete(timer.steps, state.segments, state.skipped),
        edited=False,
        segments=state.segments,
        skipped=state.skipped,
        pauses=state.pauses,
        terminal_id=state.terminal_id,
        marks=state.marks,
        auto_ended=state.auto_ended,
    )


class TimingError(ValueError):
    def __init__(self, invariant: str, message: str) -> None:
        super().__init__(f"{invariant}: {message}")
        self.invariant = invariant


def check_timing(t: Timing, *, captured_at: int | None = None) -> None:
    """Raise :class:`TimingError` unless ``t`` satisfies T1 (when ``captured_at`` is given)
    to T5 (§2.3)."""
    if captured_at is not None and captured_at != t.ended_at:
        raise TimingError("T1", "captured_at must equal timing.ended_at")
    if not t.segments:
        raise TimingError("T2", "a timing has at least one segment")
    previous = t.started_at
    for i, s in enumerate(t.segments):
        if s.started_at != previous:
            raise TimingError("T2", f"segment {i} must start where the previous one ended")
        if s.ended_at < s.started_at:
            raise TimingError("T2", f"segment {i} has a negative length")
        if (s.kind == "step") != (s.step is not None):
            raise TimingError("T2", f"segment {i}: a step segment names its step, a lap doesn't")
        previous = s.ended_at
    if previous != t.ended_at:
        raise TimingError("T2", "the last segment must end at ended_at")
    previous = t.started_at
    for i, p in enumerate(t.pauses):
        if p.start < previous or p.end < p.start or p.end > t.ended_at:
            raise TimingError("T3", f"pause {i} is out of order, overlaps, or lies outside the run")
        previous = p.end
    keys = [s.step for s in t.segments if s.step is not None] + list(t.skipped)
    if len(keys) != len(set(keys)):
        raise TimingError("T4", "a step key appears more than once")
    for i, s in enumerate(t.segments):
        if s.paused_ms != _overlap(s.started_at, s.ended_at, t.pauses):
            raise TimingError("T5", f"segment {i}: paused_ms must be its overlap with the pauses")
        if s.active_ms + s.paused_ms != s.ended_at - s.started_at:
            raise TimingError("T5", f"segment {i}: active_ms + paused_ms must be its length")
    if t.paused_ms != sum(p.end - p.start for p in t.pauses) or t.paused_ms != sum(
        s.paused_ms for s in t.segments
    ):
        raise TimingError("T5", "paused_ms must add up over pauses and segments")
    if t.active_ms != t.ended_at - t.started_at - t.paused_ms or t.active_ms != sum(
        s.active_ms for s in t.segments
    ):
        raise TimingError("T5", "active_ms must add up over segments")


# --- JSON -------------------------------------------------------------------------------


def segment_json(s: Segment) -> dict[str, Any]:
    return {
        "kind": s.kind,
        "step": s.step,
        "label": s.label,
        "started_at": format_instant(s.started_at),
        "ended_at": format_instant(s.ended_at),
        "active_ms": s.active_ms,
        "paused_ms": s.paused_ms,
        "lap_type": s.lap_type,
        "event_id": s.event_id,
        "opened_by": s.opened_by,
        "excluded": s.excluded,
    }


def mark_json(m: Mark) -> dict[str, Any]:
    return {"id": m.id, "at": format_instant(m.at), "label": m.label, "kind": m.kind}


def pause_json(p: Pause) -> dict[str, Any]:
    return {
        "start": format_instant(p.start),
        "end": format_instant(p.end),
        "id": p.id,
        "start_id": p.start_id,
        "end_id": p.end_id,
    }


def stored_lap_count(state: Mapping[str, Any]) -> int:
    """A stored state's ``lap_count``: a state stored before fold v4 has none, so its closed lap
    segments are counted, as the fold counts them."""
    count = state.get("lap_count")
    if count is not None:
        return int(count)
    return sum(1 for s in state.get("segments") or () if s.get("kind") == "lap")


def state_json(state: RunState) -> dict[str, Any]:
    """``RunState`` as the API carries it (§4.3, timers2.md §3.3), plus ``started_at`` and
    ``ended_at``."""
    o = state.open
    return {
        "status": state.status,
        "started_at": format_instant(state.started_at),
        "ended_at": None if state.ended_at is None else format_instant(state.ended_at),
        "open": None
        if o is None
        else {
            "index": o.index,
            "kind": o.kind,
            "step": o.step,
            "label": o.label,
            "started_at": format_instant(o.started_at),
            "lap_type": o.lap_type,
            "excluded": o.excluded,
            "event_id": o.event_id,
            "opened_by": o.opened_by,
        },
        "next_step": state.next_step,
        "paused_since": None if state.paused_since is None else format_instant(state.paused_since),
        "segments": [segment_json(s) for s in state.segments],
        "skipped": list(state.skipped),
        "pauses": [pause_json(p) for p in state.pauses],
        "effects": {k: {"effect": v.effect, "reason": v.reason} for k, v in state.effects.items()},
        "terminal_id": state.terminal_id,
        "next_lap_type": state.next_lap_type,
        "lap_count": state.lap_count,
        "marks": [mark_json(m) for m in state.marks],
        "last_activity_at": None
        if state.last_activity_at is None
        else format_instant(state.last_activity_at),
    }


def timing_json(t: Timing) -> dict[str, Any]:
    return {
        "started_at": format_instant(t.started_at),
        "ended_at": format_instant(t.ended_at),
        "active_ms": t.active_ms,
        "paused_ms": t.paused_ms,
        "complete": t.complete,
        "edited": t.edited,
        "segments": [segment_json(s) for s in t.segments],
        "skipped": list(t.skipped),
        "pauses": [pause_json(p) for p in t.pauses],
        "terminal_id": t.terminal_id,
        "marks": [mark_json(m) for m in t.marks],
        "auto_ended": t.auto_ended,
    }


def timing_from_json(d: Mapping[str, Any]) -> Timing:
    """A stored timing. The v2 fields (``terminal_id``, ``lap_type``, ``event_id``,
    ``opened_by``, a pause's ``id``) are None when absent: a pre-v2 stored timing (§3.3); so are
    a pause's v5 ``start_id`` and ``end_id`` on a pre-v5 one (lap-move.md §3.2). A pre-v6 one has
    no ``excluded``, ``marks`` or ``auto_ended``: false, none and false (run-epic.md §1.1)."""
    return Timing(
        started_at=parse_instant(d["started_at"]),
        ended_at=parse_instant(d["ended_at"]),
        active_ms=d["active_ms"],
        paused_ms=d["paused_ms"],
        complete=d["complete"],
        edited=d["edited"],
        segments=tuple(
            Segment(
                kind=s["kind"],
                step=s["step"],
                label=s["label"],
                started_at=parse_instant(s["started_at"]),
                ended_at=parse_instant(s["ended_at"]),
                active_ms=s["active_ms"],
                paused_ms=s["paused_ms"],
                lap_type=s.get("lap_type"),
                event_id=s.get("event_id"),
                opened_by=s.get("opened_by"),
                excluded=bool(s.get("excluded", False)),
            )
            for s in d["segments"]
        ),
        skipped=tuple(d["skipped"]),
        pauses=tuple(
            Pause(
                parse_instant(p["start"]),
                parse_instant(p["end"]),
                p.get("id"),
                p.get("start_id"),
                p.get("end_id"),
            )
            for p in d["pauses"]
        ),
        terminal_id=d.get("terminal_id"),
        marks=tuple(
            Mark(m["id"], parse_instant(m["at"]), m.get("label"), m.get("kind") or "mark")
            for m in d.get("marks") or ()
        ),
        auto_ended=bool(d.get("auto_ended", False)),
    )


# --- display ----------------------------------------------------------------------------


def fmt_duration(ms: int) -> str:
    """``m:ss`` below one hour, ``h:mm:ss`` from one hour; truncated to whole seconds;
    negative input reads ``0:00`` (§11.1)."""
    seconds = max(0, ms) // 1000
    hours, rest = divmod(seconds, 3600)
    minutes, secs = divmod(rest, 60)
    return f"{hours}:{minutes:02d}:{secs:02d}" if hours else f"{minutes}:{secs:02d}"
