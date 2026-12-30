/**
 * TS/Python parity for the cycle function (docs/specs/run-epic.md §1.6): every case in
 * shared/fixtures/run-cycle-vectors.json (generated from `run_fold.cycles`) gives the same
 * cycles here.
 */
import { afterAll, describe, expect, it } from 'vitest';

import raw from '../../../../shared/fixtures/run-cycle-vectors.json?raw';
import { currentCycle, cycles, type Cycle, type CycleSegment } from './cycles';

interface Case {
  name: string;
  laps: string[];
  segments: CycleSegment[];
  expected: Cycle[];
}
const vectors = JSON.parse(raw) as { meta: { generator_version: number }; cases: Case[] };
const ran = new Set<string>();

// A case that is skipped, filtered out or lost from the table fails the file.
afterAll(() => {
  const missing = vectors.cases.map((c) => c.name).filter((n) => !ran.has(n));
  if (missing.length) throw new Error(`run-cycle vector cases not run: ${missing.join(', ')}`);
});

describe('run cycle vectors (shared with the backend and iOS)', () => {
  it('has cases with unique names', () => {
    expect(vectors.meta.generator_version).toBe(1);
    expect(vectors.cases.length).toBeGreaterThanOrEqual(13);
    expect(new Set(vectors.cases.map((c) => c.name)).size).toBe(vectors.cases.length);
  });

  it.each(vectors.cases.map((c) => [c.name, c] as const))('%s', (name, c) => {
    const laps = c.laps.map((key) => ({ key }));
    expect(cycles(c.segments, laps)).toEqual(c.expected);
    ran.add(name);
  });

  it('names the cycle the last lap is in, and none after a step or with no cycles', () => {
    const laps = [{ key: 'in' }, { key: 'out' }];
    const lap = (lap_type: string): CycleSegment => ({ kind: 'lap', lap_type });
    expect(currentCycle([lap('in'), lap('out'), lap('in')], laps)).toBe(2);
    expect(currentCycle([{ kind: 'step', lap_type: null }], laps)).toBeNull();
    expect(currentCycle([lap('in')], [{ key: 'in' }])).toBeNull();
    expect(currentCycle([], laps)).toBeNull();
  });
});
