"""Timing stats: best, median and mean run times, per step, per lap type, laps and pauses.

Pure functions (no DB, no clock) over a topic's timed entries, mirrored by the PWA's and
the iOS app's timing chart models: ``shared/fixtures/timing-stats-vectors.json``
(generated from this module) is the contract. The rules are docs/specs/timers.md §9.1 and
timers2.md §7.4 (lap types); ``getTopicTiming`` (§9.2) serves :func:`timing_stats` over the
entries in its range.

Every duration is active time (paused time excluded) in integer milliseconds. Best, median
and mean of run totals count **complete** runs only (``timing.complete``: the version has no
steps, or every step has a segment and none was skipped). Per-step stats, lap types, laps,
pauses and the series count every timed run. Untimed entries (``timing`` None) count toward
nothing here. Step buckets and lap-type buckets are keyed separately: the shared key namespace
of timers2.md §1.1 is per timer, not per topic, so a lap type whose key equals a historic
step's never joins that step's bucket, nor the other way round.

Bad data (run-epic.md §1.4), stats v4. An **excluded entry** is counted (``runs``,
``excluded_runs``) and has its point in the series (``excluded`` true), and feeds nothing else:
no total, step, lap type, lap, pause or target. An **excluded segment** of any other entry (a
lap or a step flagged bad, or the lap an automatic end closed) is left out of its step's and
its lap type's numbers, of the run's lap sum, of the point's ``steps`` and ``lap_types`` and of
``counted_ms``; the run's own ``active_ms`` keeps it. Run totals (best, median, mean) are over
``counted_ms``. A point's ``cycles`` is the run's cycle count under its own version's lap types
(§1.6); a lap type's ``target_ms`` is the current version's, and ``runs_met`` counts the runs
whose counted time of the type reached the target of their own version (§1.7).
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass

from app.services.run_fold import Timer, Timing, cycles


@dataclass(frozen=True, slots=True)
class TimedEntry:
    entry_id: str
    captured_at: int  # epoch milliseconds
    timing: Timing | None
    excluded: bool = False  # the entry is bad data (run-epic.md §1.4)
    version: int | None = None  # the entry's topic version; None: the current one


@dataclass(frozen=True, slots=True)
class Summary:
    best_ms: int | None
    median_ms: int | None
    mean_ms: int | None


@dataclass(frozen=True, slots=True)
class StepStats:
    key: str
    label: str
    current: bool
    done: int
    skipped: int
    best_ms: int | None
    median_ms: int | None
    mean_ms: int | None


@dataclass(frozen=True, slots=True)
class LapTypeStats:
    """One lap-type key seen in range (timers2.md §7.4): ``laps`` counts its lap segments over
    every timed run; best, median and mean are over those segments' ``active_ms``. Excluded
    entries and excluded segments are left out; a type seen only in excluded segments has
    ``laps`` 0 and no durations."""

    key: str
    label: str
    laps: int
    best_ms: int | None
    median_ms: int | None
    mean_ms: int | None
    target_ms: int | None = None  # run-epic.md §1.7: the current version's target
    runs_met: int = 0  # counted runs that reached the target of their own version


@dataclass(frozen=True, slots=True)
class LapStats:
    runs_with_laps: int
    median_ms: int | None
    mean_ms: int | None


@dataclass(frozen=True, slots=True)
class PausedStats:
    runs_with_pauses: int
    median_ms: int | None


@dataclass(frozen=True, slots=True)
class SeriesPoint:
    entry_id: str
    captured_at: int
    started_at: int
    active_ms: int
    paused_ms: int
    complete: bool
    steps: Mapping[str, int]
    lap_types: Mapping[str, int]  # active_ms per lap type; untyped laps are left out
    # run-epic.md §1.4, §1.6: ``counted_ms`` is the active time less the excluded segments';
    # ``excluded`` is the entry's flag; ``cycles`` the run's cycle count.
    counted_ms: int = 0
    excluded: bool = False
    cycles: int = 0


@dataclass(frozen=True, slots=True)
class TopicTiming:
    runs: int
    complete_runs: int
    total: Summary
    steps: tuple[StepStats, ...]
    lap_types: tuple[LapTypeStats, ...]
    laps: LapStats
    paused: PausedStats
    series: tuple[SeriesPoint, ...]
    excluded_runs: int = 0  # run-epic.md §1.4: how many of ``runs`` are bad data


def median(values: Sequence[int]) -> int | None:
    """The middle value; ``floor((a + b) / 2)`` of the two middle ones for an even count."""
    if not values:
        return None
    ordered = sorted(values)
    mid = len(ordered) // 2
    return ordered[mid] if len(ordered) % 2 else (ordered[mid - 1] + ordered[mid]) // 2


def mean(values: Sequence[int]) -> int | None:
    """``floor(sum / n)``."""
    return sum(values) // len(values) if values else None


def summary(values: Sequence[int]) -> Summary:
    return Summary(best_ms=min(values, default=None), median_ms=median(values), mean_ms=mean(values))


def step_labels(versions: Mapping[int, Timer | None]) -> dict[str, str]:
    """Each step key's label in the latest version that has it."""
    labels: dict[str, str] = {}
    for number in sorted(versions):
        timer = versions[number]
        for step in timer.steps if timer is not None else ():
            labels[step.key] = step.label
    return labels


def lap_type_labels(versions: Mapping[int, Timer | None]) -> dict[str, str]:
    """Each lap-type key's label in the latest version that has it."""
    labels: dict[str, str] = {}
    for number in sorted(versions):
        timer = versions[number]
        for lap_type in timer.laps if timer is not None else ():
            labels[lap_type.key] = lap_type.label
    return labels


def _ordered(current: Sequence[str], seen: set[str]) -> list[str]:
    """The current version's keys first, in its order, then the rest by key."""
    return [k for k in current if k in seen] + sorted(seen - set(current))


def timing_stats(
    entries: Sequence[TimedEntry], versions: Mapping[int, Timer | None], current_version: int
) -> TopicTiming:
    """Timing stats over ``entries`` (already filtered to the range).

    ``versions`` maps each version number of the topic to its timer (None when that version
    isn't timed); the current version's steps and lap types come first in ``steps`` and
    ``lap_types``, in their order, then other keys seen in range, by key. Only keys seen in
    range are listed (done or skipped steps; lap types with a lap segment). A key keeps the
    label of the latest version that has it, else (steps) its latest segment's. Bad data is
    handled as the module's docstring says.
    """
    timed = sorted(
        ((e, e.timing) for e in entries if e.timing is not None),
        key=lambda p: (p[0].captured_at, p[0].entry_id),
    )
    current_timer = versions.get(current_version)
    current = [s.key for s in current_timer.steps] if current_timer is not None else []
    current_types = [t.key for t in current_timer.laps] if current_timer is not None else []
    labels = step_labels(versions)
    type_labels = lap_type_labels(versions)
    latest_labels: dict[str, str] = {}  # a key in no version: its latest segment's label

    done: dict[str, list[int]] = {}
    seen_steps: set[str] = set()
    skipped: dict[str, int] = {}
    typed: dict[str, list[int]] = {}
    met: dict[str, int] = {}
    lap_totals: list[int] = []
    paused: list[int] = []
    totals: list[int] = []
    series: list[SeriesPoint] = []
    for e, t in timed:
        own = versions.get(current_version if e.version is None else e.version)
        counted = [s for s in t.segments if not s.excluded]
        steps = {s.step: s.active_ms for s in counted if s.step is not None}
        by_type: dict[str, int] = {}
        for s in counted:
            if s.step is None and s.lap_type is not None:
                by_type[s.lap_type] = by_type.get(s.lap_type, 0) + s.active_ms
        counted_ms = t.active_ms - sum(s.active_ms for s in t.segments if s.excluded)
        series.append(
            SeriesPoint(
                entry_id=e.entry_id,
                captured_at=e.captured_at,
                started_at=t.started_at,
                active_ms=t.active_ms,
                paused_ms=t.paused_ms,
                complete=t.complete,
                steps=steps,
                lap_types=by_type,
                counted_ms=counted_ms,
                excluded=e.excluded,
                cycles=len(cycles(t.segments, own.laps)) if own is not None else 0,
            )
        )
        if e.excluded:  # counted as a run, and nothing else
            continue
        for s in t.segments:
            if s.step is not None:
                seen_steps.add(s.step)
                latest_labels[s.step] = s.label
                if not s.excluded:
                    done.setdefault(s.step, []).append(s.active_ms)
            elif s.lap_type is not None:
                durations = typed.setdefault(s.lap_type, [])
                if not s.excluded:
                    durations.append(s.active_ms)
        for key in t.skipped:
            skipped[key] = skipped.get(key, 0) + 1
        for lap_type in own.laps if own is not None else ():
            if lap_type.target_ms is not None and by_type.get(lap_type.key, 0) >= lap_type.target_ms:
                met[lap_type.key] = met.get(lap_type.key, 0) + 1
        laps = [s.active_ms for s in counted if s.kind == "lap"]
        if laps:
            lap_totals.append(sum(laps))
        if t.paused_ms > 0:  # a zero-length pause doesn't count
            paused.append(t.paused_ms)
        if t.complete:
            totals.append(counted_ms)

    targets = {lt.key: lt.target_ms for lt in current_timer.laps} if current_timer is not None else {}
    return TopicTiming(
        runs=len(timed),
        excluded_runs=sum(1 for e, _ in timed if e.excluded),
        complete_runs=len(totals),
        total=summary(totals),
        steps=tuple(
            StepStats(
                key=key,
                label=labels.get(key) or latest_labels.get(key, key),
                current=key in current,
                done=len(done.get(key, [])),
                skipped=skipped.get(key, 0),
                best_ms=min(done.get(key, []), default=None),
                median_ms=median(done.get(key, [])),
                mean_ms=mean(done.get(key, [])),
            )
            for key in _ordered(current, seen_steps | skipped.keys())
        ),
        lap_types=tuple(
            LapTypeStats(
                key=key,
                label=type_labels.get(key, key),
                laps=len(typed[key]),
                best_ms=min(typed[key], default=None),
                median_ms=median(typed[key]),
                mean_ms=mean(typed[key]),
                target_ms=targets.get(key),
                runs_met=met.get(key, 0),
            )
            for key in _ordered(current_types, set(typed))
        ),
        laps=LapStats(runs_with_laps=len(lap_totals), median_ms=median(lap_totals), mean_ms=mean(lap_totals)),
        paused=PausedStats(runs_with_pauses=len(paused), median_ms=median(paused)),
        series=tuple(series),
    )
