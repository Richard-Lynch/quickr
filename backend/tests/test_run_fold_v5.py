"""Fold v5 (docs/specs/lap-move.md §3.3): ``move(target, to)``. The named cases are the shared
vectors (``test_run_fold_vectors.py``, §5.1); this file holds the properties of §3.3 and §5.2
over random runs with random moves:

- **Determinism (M1-FOLD, extended).** Moves are arrival-ordered edits like removes: arrival
  orders that keep terminals, reopens, removes and moves in order among themselves and after
  their targets give the same state.
- **T1 to T5** on every stopped output, and the live clocks' invariants on every open one.
- **A move only retimes.** Pass 2 never sees a move, so every other event's effect, and every
  segment's kind, label, lap type and opener, are what the run folds to without its moves.
"""

from __future__ import annotations

import random
from dataclasses import replace

import pytest

from app.services import run_fold
from app.services.run_fold import Event, RunState, Timer
from tests.test_run_fold_v4 import RUN, START, TIMERS, S, check_sums, e, eid, fold, random_run

ORDERED_V5: frozenset[str] = frozenset({"stop", "discard", "reopen", "remove", "move"})


def add_moves(rng: random.Random, events: list[Event]) -> list[Event]:
    """``events`` with random moves inserted, each after its target (mostly), aimed mostly at a
    boundary or pause edge, with ``to`` near the target and an ``at`` mostly after both."""
    out = list(events)
    state = run_fold.fold(RUN, Timer(), events)  # what is movable, roughly (the timer only relabels)
    movable = {s.event_id for s in state.segments} | {p.start_id for p in state.pauses}
    movable |= {p.end_id for p in state.pauses}
    for n in range(rng.randint(1, 5)):
        if len(out) < 2:
            break
        aimed = [x for x in out[1:] if x.id.lower() in movable]
        candidates = [x for x in out[1:] if x.type in ("next", "lap", "pause", "resume")]
        pick = rng.random()
        pool = aimed if aimed and pick < 0.7 else candidates if candidates and pick < 0.9 else out
        target = rng.choice(pool)
        to = target.at + rng.choice([-1, 1]) * rng.choice([1, 999, 1000, 2 * S, 5 * S, 20 * S, 60 * S])
        if rng.random() < 0.1:
            to = rng.choice([x.at for x in out])  # exactly another instant: a strict window's edge
        at = max(to, target.at) + rng.choice([0, 0, 1, 10 * S, 300 * S])
        if rng.random() < 0.1:
            at = to - 1  # beyond its own `at`
        move = Event(id=eid(500 + n), type="move", at=at, target=target.id, to=to)
        position = out.index(target) + 1 if rng.random() < 0.9 else rng.randint(1, len(out))
        out.insert(rng.randint(position, len(out)), move)
        if rng.random() < 0.05:
            out.append(move)  # a replay
    return out


def must_keep_order_v5(a: Event, b: Event) -> bool:
    if a.type in ORDERED_V5 and b.type in ORDERED_V5:
        return True
    return (a.type in ORDERED_V5 and a.target == b.id) or (b.type in ORDERED_V5 and b.target == a.id)


def reorder_v5(rng: random.Random, events: list[Event]) -> list[Event]:
    """A random topological order of :func:`must_keep_order_v5` (the start first)."""
    n = len(events)
    after: list[list[int]] = [[] for _ in range(n)]
    blockers = [0] * n
    for i in range(n):
        for k in range(i + 1, n):
            if must_keep_order_v5(events[i], events[k]):
                after[i].append(k)
                blockers[k] += 1
    ready = [i for i in range(n) if blockers[i] == 0]
    out: list[Event] = []
    while ready:
        i = ready.pop(rng.randrange(len(ready)))
        out.append(events[i])
        for k in after[i]:
            blockers[k] -= 1
            if blockers[k] == 0:
                ready.append(k)
    assert len(out) == n
    return out


def check_v5(state: RunState, timer: Timer) -> None:
    """:func:`check_sums` (T1 to T5 when stopped), plus the pauses' order and the open clock."""
    check_sums(state, timer)
    previous = state.started_at
    for p in state.pauses:
        assert previous <= p.start <= p.end
        previous = p.end
    if state.paused_since is not None:
        assert state.paused_since >= previous
    if state.status == "stopped":
        assert state.ended_at is not None
        assert previous <= state.ended_at


def test_moves_keep_the_m1_fold_property_and_t1_to_t5() -> None:
    rng = random.Random(20261129)
    applied = out_of_range = no_target = stopped = 0
    for _ in range(3000):
        timer, events = random_run(rng)
        events = add_moves(rng, events)
        state = run_fold.fold(RUN, timer, events)
        check_v5(state, timer)
        moves = list({x.id: x for x in events if x.type == "move"}.values())
        reasons = [state.effects[x.id].reason for x in moves]
        applied += reasons.count(None)
        out_of_range += reasons.count("out_of_range")
        no_target += reasons.count("no_target")
        stopped += state.status == "stopped" and None in reasons
        for _ in range(4):
            assert run_fold.fold(RUN, timer, reorder_v5(rng, events)) == state
    assert applied > 1000  # the generator reaches applied moves often
    assert out_of_range > 300  # and moves outside their windows
    assert no_target > 300
    assert stopped > 250  # and moved stopped runs (T1 to T5)


def test_a_move_only_retimes() -> None:
    """lap-move.md §3.3: pass 2 runs on the original instants and pass 3 can't reorder, so a
    run's moves change no other event's effect, no segment's identity or label, and no count."""
    rng = random.Random(5)
    for _ in range(1500):
        timer, events = random_run(rng)
        moved = add_moves(rng, events)
        with_moves = run_fold.fold(RUN, timer, moved)
        without = run_fold.fold(RUN, timer, events)
        assert {
            k: v for k, v in with_moves.effects.items() if k not in {x.id for x in moved if x.type == "move"}
        } == without.effects

        def shape(s: RunState) -> object:
            return (
                s.status,
                [(x.kind, x.step, x.label, x.lap_type, x.event_id, x.opened_by) for x in s.segments],
                [(p.id, p.start_id, p.end_id) for p in s.pauses],
                None if s.open is None else replace(s.open, started_at=0),
                s.paused_since is None,
                s.skipped,
                s.terminal_id,
                s.lap_count,
                s.next_lap_type,
                s.next_step,
            )

        assert shape(with_moves) == shape(without)


@pytest.mark.parametrize("timer", TIMERS, ids=lambda t: f"{len(t.steps)}s{len(t.laps)}l")
def test_a_fold_with_moves_is_pure(timer: Timer) -> None:
    rng = random.Random(11)
    _, events = random_run(rng)
    events = add_moves(rng, events)
    assert run_fold.fold(RUN, timer, events) == run_fold.fold(RUN, timer, events)


def test_a_move_needs_to() -> None:
    with pytest.raises(ValueError, match="`to`"):
        fold([e(1, "lap", 60, seg=0), Event(eid(2), "move", 90 * S, target=eid(1))])


def test_a_replayed_move_keeps_its_first_occurrence() -> None:
    lap = e(1, "lap", 60, seg=0)
    first = Event(eid(2), "move", 90 * S, target=eid(1), to=50 * S)
    state = fold([lap, first, replace(first, to=40 * S)])
    assert state.open is not None
    assert state.open.started_at == 50 * S


def test_a_move_targets_by_provenance_never_by_owner() -> None:
    """A user pause a gap took over is owned by the stop (Pause.id) but started by the user's
    pause (start_id): the move names the pause event; naming the stop is no_target."""
    events = [e(1, "pause", 30), e(2, "stop", 60), e(3, "reopen", 90, target=2), e(4, "stop", 120)]
    by_pause = fold([*events, Event(eid(5), "move", 200 * S, target=eid(1), to=40 * S)])
    by_owner = fold([*events, Event(eid(5), "move", 200 * S, target=eid(2), to=40 * S)])
    assert [(p.start, p.id, p.start_id) for p in by_pause.pauses] == [(40 * S, eid(2), eid(1))]
    assert by_pause.effects[eid(5)].effect == "applied"
    assert by_owner.effects[eid(5)].reason == "no_target"


def test_start_is_the_floor_of_every_window() -> None:
    state = fold(
        [
            e(1, "pause", 0),
            e(2, "resume", 10, pause=1),
            Event(eid(3), "move", 20 * S, target=eid(2), to=5 * S),
        ]
    )
    assert state.pauses[0].end == 5 * S
    early = fold([e(1, "lap", 10, seg=0), Event(eid(3), "move", 20 * S, target=eid(1), to=-1)])
    assert early.effects[eid(3)].reason == "out_of_range"
    assert START.at == 0
