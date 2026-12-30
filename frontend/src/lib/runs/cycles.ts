/**
 * Cycles (docs/specs/run-epic.md §1.6): derived from a run's lap segments, never stored. A
 * port of `run_fold.cycles` (backend/app/services/run_fold.py); `shared/fixtures/
 * run-cycle-vectors.json` is the contract the server, the PWA and the iOS app all check.
 */
import type { LapType, SegmentKind } from './types';

/** One cycle: its 1-based `number` and the half-open range `[start, end)` of segment indices. */
export interface Cycle {
  number: number;
  start: number;
  end: number;
}

/** What the rule reads of a segment, closed or open. */
export interface CycleSegment {
  kind: SegmentKind;
  lap_type: string | null;
}

/**
 * The cycles of `segments` (in time order; the open segment may be appended): a new cycle
 * starts at every lap whose type is the timer's first lap type, and at the first lap of the
 * run. Steps belong to no cycle. With fewer than two lap types there are no cycles.
 */
export function cycles(
  segments: readonly CycleSegment[],
  laps: readonly Pick<LapType, 'key'>[],
): Cycle[] {
  const first = laps[0]?.key;
  if (laps.length < 2 || first === undefined) return [];
  const starts: number[] = [];
  let seenLap = false;
  segments.forEach((s, i) => {
    if (s.kind !== 'lap') return;
    if (!seenLap || s.lap_type === first) starts.push(i);
    seenLap = true;
  });
  return starts.map((start, n) => ({
    number: n + 1,
    start,
    end: starts[n + 1] ?? segments.length,
  }));
}

/** The number of the cycle the last segment is in (the open one, when appended); null: none. */
export function currentCycle(
  segments: readonly CycleSegment[],
  laps: readonly Pick<LapType, 'key'>[],
): number | null {
  const last = cycles(segments, laps).at(-1);
  return last?.end === segments.length && segments.at(-1)?.kind === 'lap' ? last.number : null;
}
