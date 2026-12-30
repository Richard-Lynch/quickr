"""Fold v6 (docs/specs/run-epic.md §1.2 to §1.6): one test per vector name of §1.10, each checking
that the case does what its name says, and ``test_untyped_equals_v5`` over every earlier case.

The cases and their expected outputs are ``shared/fixtures/run-fold-vectors.json`` (``cases_v6``),
built by ``tests/test_run_fold_vectors.py``; these tests fold the same events and assert the
behaviour in words, so a wrong rule can't hide behind a regenerated file.
"""

from __future__ import annotations

import pytest

from app.services import run_fold
from app.services.run_fold import Event, LapType, Mark, Timer
from tests.test_run_fold_vectors import CASES, RUN, T0, V6, eid, fold_case, timer_of

OK = ("applied", None)
OUT = ("void", "out_of_range")
NO = ("void", "no_target")
GONE = ("void", "deleted")
S = 1000


def state(name: str) -> run_fold.RunState:
    return fold_case(*V6[name])


def timing(name: str) -> run_fold.Timing:
    s = state(name)
    t = run_fold.project_timing(s, timer_of(V6[name][0]))
    assert s.ended_at is not None
    run_fold.check_timing(t, captured_at=s.ended_at)  # T1 to T5 hold for every v6 timing
    return t


def eff(name: str, *numbers: int) -> list[tuple[str, str | None]]:
    effects = state(name).effects
    return [(effects[eid(n)].effect, effects[eid(n)].reason) for n in numbers]


def sec(ms: int | None) -> float | None:
    return None if ms is None else (ms - T0) / S


def labels(name: str) -> list[str]:
    s = state(name)
    return [x.label for x in s.segments] + ([s.open.label] if s.open else [])


def spans(name: str) -> list[tuple[float | None, float | None]]:
    return [(sec(x.started_at), sec(x.ended_at)) for x in state(name).segments]


def flags(name: str) -> list[bool]:
    s = state(name)
    return [x.excluded for x in s.segments] + ([s.open.excluded] if s.open else [])


def marks(name: str) -> list[tuple[int, float | None, str | None, str]]:
    return [(int(m.id[-4:]), sec(m.at), m.label, m.kind) for m in state(name).marks]


def pauses(name: str) -> list[tuple[float | None, float | None]]:
    return [(sec(p.start), sec(p.end)) for p in state(name).pauses]


def test_every_v6_case_is_tested_here() -> None:
    """One test per vector name (run-epic.md §4.2); the extra ``last_activity_at_*`` cases belong
    to ``test_last_activity_at_cases``."""
    tested = {n.removeprefix("test_") for n in globals() if n.startswith("test_")}
    assert {n for n in V6 if not n.startswith("last_activity_at_")} <= tested


def test_every_open_v6_state_keeps_the_clock_whole() -> None:
    for name in V6:
        s = state(name)
        if s.status == "stopped":
            timing(name)
        assert s.last_activity_at is None or s.open is not None, name
        assert (s.open is not None) == (s.status in ("running", "paused")), name


# --- §1.2: a lap names its type ---------------------------------------------------------------


def test_typed_lap_basic() -> None:
    assert labels("typed_lap_basic") == ["Inhale 1", "Hold 1", "Exhale 1"]
    assert [x.lap_type for x in state("typed_lap_basic").segments] == ["inhale", "hold", "exhale"]


def test_typed_lap_skips_stage() -> None:
    """Inhale straight to Exhale: no Hold is recorded, and the next unnamed lap follows on."""
    s = state("typed_lap_skips_stage")
    assert labels("typed_lap_skips_stage") == ["Inhale 1", "Exhale 1", "Rest 1", "Inhale 2"]
    assert s.next_lap_type == "hold"
    assert s.lap_count == 3


def test_typed_lap_unknown_key() -> None:
    """A key the timer doesn't have reads as no name: the lap rotates."""
    assert labels("typed_lap_unknown_key") == ["Inhale 1", "Hold 1", "Rest 1"]
    assert eff("typed_lap_unknown_key", 1) == [OK]


def test_untyped_equals_v5() -> None:
    """Rules 2 and 3 give the ordinal rule's types and labels when no lap names its type: the
    vector, and every case of the earlier folds, whatever else happens in it."""
    assert labels("untyped_equals_v5") == ["Inhale 1", "Hold 1", "Exhale 1", "Rest 1", "Inhale 2", "Hold 2"]
    for name, (timer_name, _events, _frozen) in CASES.items():
        s = fold_case(*CASES[name])
        laps = timer_of(timer_name).laps
        seen = [x for x in s.segments if x.kind == "lap"] + (
            [s.open] if s.open and s.open.kind == "lap" else []
        )
        for n, lap in enumerate(seen, start=1):
            assert (lap.lap_type, lap.label) == run_fold.lap_typing(n, laps), (name, n)
        if s.open is not None and laps:
            assert s.next_lap_type == run_fold.lap_typing(len(seen) + 1, laps)[0], name
        assert not s.marks, name
        assert not any(x.excluded for x in s.segments), name


def test_typed_then_untyped_rotates() -> None:
    """An unnamed lap takes the type after the previous lap's, wrapping; the ordinal counts laps
    of the same type."""
    assert labels("typed_then_untyped_rotates") == [
        "Inhale 1",
        "Rest 1",
        "Inhale 2",
        "Hold 1",
        "Inhale 3",
        "Hold 2",
    ]
    assert state("typed_then_untyped_rotates").next_lap_type == "exhale"


def test_typed_remove_keeps_names() -> None:
    """Removing Hold merges it into Inhale; Exhale and Rest keep their names (under the ordinal
    rule they would have become Hold and Exhale)."""
    assert labels("typed_remove_keeps_names") == ["Inhale 1", "Exhale 1", "Rest 1", "Inhale 2"]
    assert spans("typed_remove_keeps_names")[0] == (0, 20)
    assert eff("typed_remove_keeps_names", 1, 5) == [GONE, OK]


def test_no_lap_types_unchanged() -> None:
    s = state("no_lap_types_unchanged")
    assert labels("no_lap_types_unchanged") == ["Lap 1", "Lap 2", "Lap 3"]
    assert [x.lap_type for x in s.segments] == [None, None, None]


def test_laps_after_steps() -> None:
    assert labels("laps_after_steps") == ["Warmup", "Run 1", "Walk 1", "Run 2"]


def test_lap_removed_within_grace_is_unbroken() -> None:
    """§2.9: the lift's Rest, removed by the re-press, leaves one unbroken Inhale and no ghost for
    the slide that follows."""
    assert labels("lap_removed_within_grace_is_unbroken") == ["Inhale 1", "Hold 1"]
    assert spans("lap_removed_within_grace_is_unbroken") == [(0, 40)]
    assert eff("lap_removed_within_grace_is_unbroken", 1, 2, 3) == [GONE, OK, OK]


def test_make_timing_takes_named_types_flags_and_marks() -> None:
    """§1.2 to §1.4, an edit: named types by position, unnamed ones rotate; flags by position;
    marks inside the new range are kept, with their ids."""
    timer = Timer(laps=[LapType("a", "A"), LapType("b", "B"), LapType("c", "C")])
    kept, dropped = Mark("m1", 15 * S, "in"), Mark("m2", 99 * S)
    t = run_fold.make_timing(
        0,
        [(None, 10 * S), (None, 20 * S), (None, 30 * S), (None, 40 * S)],
        (),
        [],
        timer=timer,
        edited=True,
        lap_types=[None, "c", None, "nope"],
        excluded=[False, True],
        marks=[dropped, kept],
    )
    assert [x.label for x in t.segments] == ["A 1", "C 1", "A 2", "B 1"]
    assert [x.excluded for x in t.segments] == [False, True, False, False]
    assert t.marks == (kept,)
    assert (t.auto_ended, t.edited) == (False, True)
    run_fold.check_timing(t, captured_at=40 * S)


# --- §1.3: marks ------------------------------------------------------------------------------


def test_mark_applied() -> None:
    """Listed by instant then id, with "mark" for a kind that wasn't sent; no segment changes."""
    assert marks("mark_applied") == [(3, 30, "cough", "mark"), (4, 30, None, "mark"), (2, 90, None, "later")]
    assert spans("mark_applied") == [(0, 60)]
    assert state("mark_applied").lap_count == 1


def test_mark_before_start() -> None:
    assert eff("mark_before_start", 1, 2) == [("void", "before_start"), OK]  # on the start is inside


def test_mark_after_stop() -> None:
    assert eff("mark_after_stop", 2, 3) == [("void", "after_stop"), OK]  # on the end is inside
    assert [m.id for m in timing("mark_after_stop").marks] == [eid(3)]


def test_mark_removed() -> None:
    assert eff("mark_removed", 1, 3) == [GONE, OK]
    assert eff("mark_removed", 4) == [NO]  # a remove stamped before its mark
    assert marks("mark_removed") == [(2, 40, None, "mark")]


def test_mark_moved() -> None:
    assert marks("mark_moved") == [(1, 20, None, "mark")]
    assert eff("mark_moved", 2, 3, 4, 7) == [OK, OUT, OUT, GONE]


def test_mark_late_merge() -> None:
    """A mark that arrives after the stop, stamped inside the run, is in the timing."""
    t = timing("mark_late_merge")
    assert [(sec(m.at), m.label) for m in t.marks] == [(70, "late")]
    assert not t.edited


# --- §1.4: the bad-data flag ------------------------------------------------------------------


def test_exclude_lap() -> None:
    t = timing("exclude_lap")
    assert [x.excluded for x in t.segments] == [False, True, False]
    assert (t.active_ms, [x.active_ms for x in t.segments]) == (180 * S, [60 * S] * 3)  # the time happened


def test_exclude_first_segment() -> None:
    """The run id names the start's segment."""
    assert flags("exclude_first_segment") == [True, False]


def test_exclude_last_wins() -> None:
    """The last applied one by arrival, whatever its ``at``."""
    assert flags("exclude_last_wins") == [False, False, True]
    assert eff("exclude_last_wins", 3, 4, 5, 6) == [OK] * 4


def test_exclude_removed_target() -> None:
    assert eff("exclude_removed_target", 3, 5, 6, 8) == [GONE, NO, NO, NO]
    assert flags("exclude_removed_target") == [False, False]


def test_exclude_open_segment() -> None:
    s = state("exclude_open_segment")
    assert s.open is not None
    assert (s.open.excluded, s.open.event_id, s.open.opened_by) == (True, eid(1), "lap")


# --- §1.5: the start and the end move ---------------------------------------------------------


def test_move_start_earlier() -> None:
    s = state("move_start_earlier")
    assert (sec(s.started_at), spans("move_start_earlier")) == (-30, [(-30, 60)])
    assert s.segments[0].active_ms == 90 * S


def test_move_start_later() -> None:
    t = timing("move_start_later")
    assert (sec(t.started_at), sec(t.ended_at), t.active_ms) == (30, 120, 90 * S)


def test_move_start_out_of_range() -> None:
    """Past the first pause, on it, more than 24 hours back, past 7 days from the end, and later
    than the move's own stamp; a merged start is no target."""
    assert eff("move_start_out_of_range", 5, 6, 7, 8, 9) == [OUT] * 5
    assert eff("move_start_out_of_range", 11) == [NO]
    assert sec(state("move_start_out_of_range").started_at) == 0


def test_move_stop() -> None:
    t = timing("move_stop")
    assert eff("move_stop", 3, 4, 5, 6) == [OK, OK, OUT, OUT]
    assert (sec(t.ended_at), spans("move_stop")[-1], t.terminal_id) == (150, (60, 150), eid(2))


def test_move_stop_reopened_is_no_target() -> None:
    assert eff("move_stop_reopened_is_no_target", 4) == [NO]


def test_move_stop_paused_run() -> None:
    """The pause the stop ended ends with the moved stop, both ways; its start is the bound."""
    assert eff("move_stop_paused_run", 3, 4, 5) == [OK, OK, OUT]
    t = timing("move_stop_paused_run")
    assert (pauses("move_stop_paused_run"), sec(t.ended_at)) == ([(60, 150)], 150)
    assert (t.active_ms, t.paused_ms) == (60 * S, 90 * S)


def test_move_past_seven_days_is_out_of_range() -> None:
    """A boundary of an open run can't be moved past the run's maximum length (the stop that ends
    it, the automatic one included, could then never be stored after it)."""
    name = "move_past_seven_days_is_out_of_range"
    assert eff(name, 3, 4) == [OUT, OK]
    week = run_fold.MAX_RUN_MS / S
    assert (pauses(name), sec(state(name).last_activity_at)) == ([(10, week - 50)], week - 50)


def test_move_to_exactly_seven_days_is_out_of_range() -> None:
    """The limit itself is refused: the latest stop is at that instant and a move's window is
    strict, so a boundary moved onto it would be undone by the stop. One millisecond before is
    applied and stays applied once the run is stopped at the limit."""
    name = "move_to_exactly_seven_days_is_out_of_range"
    assert eff(name, 3, 4, 5) == [OUT, OK, OK]
    week = run_fold.MAX_RUN_MS / S
    assert pauses(name) == [(10, week - 0.001)]
    t = timing(name)
    assert t.ended_at - t.started_at == run_fold.MAX_RUN_MS


def test_move_stop_seven_days() -> None:
    assert eff("move_stop_seven_days", 2, 3) == [OUT, OK]
    t = timing("move_stop_seven_days")
    assert t.ended_at - t.started_at == run_fold.MAX_RUN_MS


# --- §1.6: the automatic stop and Carry on ----------------------------------------------------


def test_auto_stop_is_an_ordinary_stop() -> None:
    s = state("auto_stop_is_an_ordinary_stop")
    assert (s.status, s.terminal_id, sec(s.ended_at)) == ("stopped", eid(2), 360)
    assert eff("auto_stop_is_an_ordinary_stop", 3, 4, 5) == [
        ("void", "already_closed"),
        OK,
        ("void", "after_stop"),
    ]


def test_auto_stop_excludes_while_terminal() -> None:
    """The segment the automatic stop closed is bad data; the others aren't."""
    assert flags("auto_stop_excludes_while_terminal") == [False, True]


def test_auto_stop_sets_auto_ended() -> None:
    assert timing("auto_stop_excludes_while_terminal").auto_ended
    t = timing("auto_stop_sets_auto_ended")  # an explicit exclude(false) wins over the derived flag
    assert (t.auto_ended, [x.excluded for x in t.segments]) == (True, [False, False])
    assert not timing("move_stop").auto_ended


def test_reopen_active_restores_lap_whole() -> None:
    """No pause, the original start, no exclusion, and a fresh limit from the reopen."""
    s = state("reopen_active_restores_lap_whole")
    assert s.open is not None
    assert (s.status, sec(s.open.started_at), s.open.excluded, s.open.label) == (
        "running",
        60,
        False,
        "Hold 1",
    )
    assert (s.pauses, s.paused_since, s.terminal_id, s.auto_ended) == ((), None, None, False)
    assert sec(s.last_activity_at) == 2000


def test_reopen_active_is_no_wall() -> None:
    assert eff("reopen_active_is_no_wall", 5) == [OK]
    assert spans("reopen_active_is_no_wall") == [(0, 60), (60, 300)]


def test_reopen_pause_unchanged() -> None:
    """Without the flag (or with "pause") the gap is a pause and a wall, as in fold v4 and v5."""
    assert pauses("reopen_pause_unchanged") == [(360, 500)]
    assert eff("reopen_pause_unchanged", 5) == [OUT]
    plain = [
        e if e["type"] != "reopen" else {k: v for k, v in e.items() if k != "gap"}
        for e in V6["reopen_pause_unchanged"][1]
    ]
    assert fold_case("smoke", plain, None) == state("reopen_pause_unchanged")


def test_reopen_active_manual_stop_arrives_before_reopen() -> None:
    name = "reopen_active_manual_stop_arrives_before_reopen"
    assert eff(name, 3, 4) == [("void", "already_closed"), OK]
    assert state(name).status == "running"


def test_reopen_active_manual_stop_arrives_after_reopen() -> None:
    name = "reopen_active_manual_stop_arrives_after_reopen"
    t = timing(name)
    assert (t.terminal_id, sec(t.ended_at), t.auto_ended, t.paused_ms) == (eid(4), 600, False, 0)
    assert flags(name) == [False, False]


def test_reopen_active_reverted_by_discard() -> None:
    name = "reopen_active_reverted_by_discard"
    assert eff(name, 3, 4) == [("void", "reverted"), OK]
    t = timing(name)
    assert (t.terminal_id, t.auto_ended, flags(name)) == (eid(2), True, [False, True])


def test_reopen_active_from_entry_only() -> None:
    """What the entry-only device must synthesise: the one segment open from the run's start."""
    s = state("reopen_active_from_entry_only")
    assert s.open is not None
    assert (sec(s.open.started_at), s.open.opened_by, s.pauses, sec(s.last_activity_at)) == (
        0,
        "start",
        (),
        900,
    )


def test_reopen_active_revives_after_stop_taps() -> None:
    name = "reopen_active_revives_after_stop_taps"
    before = fold_case("smoke", V6[name][1][:-1], None)
    assert before.effects[eid(3)] == run_fold.Effect("void", "after_stop")
    assert eff(name, 3) == [OK]
    assert labels(name) == ["Inhale 1", "Hold 1", "Exhale 1"]


def test_last_activity_at_cases() -> None:
    """The latest of the open segment's start (after a move), the last closed pause's end and the
    last applied reopen; None once the run is closed."""
    got = {n: sec(state(n).last_activity_at) for n in V6 if n.startswith("last_activity_at_")}
    assert got == {
        "last_activity_at_cases": 90,
        "last_activity_at_open_segment": 45,
        "last_activity_at_reopen": 2000,
        "last_activity_at_paused": 60,
        "last_activity_at_stopped": None,
        "last_activity_at_last_reopen_wins": 600,
    }
    assert eff("last_activity_at_last_reopen_wins", 1, 2, 3, 4) == [OK] * 4
    assert pauses("last_activity_at_last_reopen_wins") == []


# --- auto_end_at ------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("name", "expected"),
    [("last_activity_at_cases", 390), ("last_activity_at_paused", None), ("last_activity_at_stopped", None)],
)
def test_auto_end_at_is_last_activity_plus_the_limit(name: str, expected: float | None) -> None:
    timer = Timer(laps=timer_of("smoke").laps, auto_end_ms=300 * S)
    assert sec(run_fold.auto_end_at(state(name), timer)) == expected
    assert run_fold.auto_end_at(state(name), timer_of("smoke")) is None  # no limit on the timer


def test_an_exclude_without_its_flag_is_a_programming_error() -> None:
    events = [Event(RUN, "start", T0), Event(eid(1), "exclude", T0 + S, target=RUN)]
    with pytest.raises(ValueError, match="excluded"):
        run_fold.fold(RUN, Timer(), events)
