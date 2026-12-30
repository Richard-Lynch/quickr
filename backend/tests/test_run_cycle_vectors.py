"""Cycles (docs/specs/run-epic.md §1.6): generates ``shared/fixtures/run-cycle-vectors.json``.

A cycle is derived, never stored: one pure function over a run's segments in time order, ported
by each client with the fold. ``make vectors`` rewrites the file; without it this module fails
when the committed file is stale.
"""

from __future__ import annotations

import itertools
from typing import Any

from app.services import run_fold
from app.services.run_fold import LapType, Segment
from tests.vectors import FIXTURES_DIR, check_or_write, dump_cases

PATH = FIXTURES_DIR / "run-cycle-vectors.json"
GENERATOR_VERSION = 1

SMOKE = ["inhale", "hold", "exhale", "rest"]
STEP = "step"  # a segment that is a step, in the shorthand below

# name -> (the timer's lap type keys, the segments in time order: a lap's type, None for a lap
# with no type, STEP for a step). The open segment, if any, is simply the last one.
CASES: dict[str, tuple[list[str], list[str | None]]] = {
    # The spec's example: Inhale, Rest, Inhale, Hold, Exhale, Rest is two cycles.
    "cycle_spec_example": (SMOKE, ["inhale", "rest", "inhale", "hold", "exhale", "rest"]),
    "cycle_two_firsts_in_a_row": (SMOKE, ["inhale", "inhale", "hold"]),
    "cycle_full_rotation_twice": (SMOKE, [*SMOKE, *SMOKE]),
    # The first lap starts a cycle whatever its type.
    "cycle_first_lap_is_not_the_first_type": (SMOKE, ["hold", "exhale", "inhale", "hold"]),
    "cycle_never_the_first_type": (SMOKE, ["hold", "rest", "hold"]),
    # Steps belong to no cycle; the indices still count them.
    "cycle_steps_then_laps": (SMOKE, [STEP, STEP, "inhale", "hold", "inhale"]),
    "cycle_steps_only": (SMOKE, [STEP, STEP]),
    "cycle_one_lap": (SMOKE, ["inhale"]),
    "cycle_open_segment_starts_one": (SMOKE, ["inhale", "hold", "exhale", "rest", "inhale"]),
    "cycle_two_lap_types": (["run", "walk"], ["run", "walk", "run", "walk", "run"]),
    # Fewer than two lap types: no cycles.
    "cycle_one_lap_type_has_none": (["lap"], ["lap", "lap", "lap"]),
    "cycle_no_lap_types_has_none": ([], [None, None]),
    "cycle_no_segments": (SMOKE, []),
}


def segments_of(kinds: list[str | None]) -> list[Segment]:
    return [
        Segment(
            kind="step" if k == STEP else "lap",
            step="s" if k == STEP else None,
            label="",
            started_at=i,
            ended_at=i + 1,
            active_ms=1,
            paused_ms=0,
            lap_type=None if k == STEP else k,
        )
        for i, k in enumerate(kinds)
    ]


def evaluate(laps: list[str], kinds: list[str | None]) -> list[dict[str, int]]:
    found = run_fold.cycles(segments_of(kinds), [LapType(k, k.title()) for k in laps])
    return [{"number": c.number, "start": c.start, "end": c.end} for c in found]


def build() -> dict[str, Any]:
    return {
        "meta": {
            "generator": "backend/tests/test_run_cycle_vectors.py",
            "generator_version": GENERATOR_VERSION,
            "semantics": [
                "docs/specs/run-epic.md §1.6. `laps` is the timer's lap type keys in order; `segments` "
                "the run's segments in time order (the open one last, if any), each {kind, lap_type}. "
                "A new cycle starts at every lap whose type is the first lap type, and at the first lap "
                "of the run. Steps belong to no cycle. With fewer than two lap types there are no "
                "cycles. Each expected cycle is its 1-based number and the half-open index range "
                "[start, end) into `segments`; the count is the list's length.",
            ],
        },
        "cases": [
            {
                "name": name,
                "laps": laps,
                "segments": [
                    {"kind": "step" if k == STEP else "lap", "lap_type": None if k == STEP else k}
                    for k in kinds
                ],
                "expected": evaluate(laps, kinds),
            }
            for name, (laps, kinds) in CASES.items()
        ],
    }


def test_run_cycle_vectors_match_committed() -> None:
    check_or_write(PATH, dump_cases(build()))


def spans(name: str) -> list[tuple[int, int]]:
    return [(c["start"], c["end"]) for c in evaluate(*CASES[name])]


def test_the_specs_examples() -> None:
    assert spans("cycle_spec_example") == [(0, 2), (2, 6)]
    assert spans("cycle_two_firsts_in_a_row") == [(0, 1), (1, 3)]
    assert spans("cycle_first_lap_is_not_the_first_type") == [(0, 2), (2, 4)]
    assert spans("cycle_never_the_first_type") == [(0, 3)]
    assert spans("cycle_steps_then_laps") == [(2, 4), (4, 5)]
    assert spans("cycle_open_segment_starts_one") == [(0, 4), (4, 5)]


def test_no_cycles() -> None:
    for name in (
        "cycle_steps_only",
        "cycle_one_lap_type_has_none",
        "cycle_no_lap_types_has_none",
        "cycle_no_segments",
    ):
        assert spans(name) == [], name


def test_cycles_are_numbered_and_cover_every_lap_once() -> None:
    for name, (laps, kinds) in CASES.items():
        found = evaluate(laps, kinds)
        assert [c["number"] for c in found] == list(range(1, len(found) + 1)), name
        if found:
            assert found[-1]["end"] == len(kinds), name
            assert all(a["end"] == b["start"] for a, b in itertools.pairwise(found)), name
            assert all(k == STEP for k in kinds[: found[0]["start"]]), name
