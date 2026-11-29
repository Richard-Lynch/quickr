/**
 * TS/Python parity for backdated taps (docs/specs/lap-move.md §2.2): every case in
 * shared/fixtures/run-backdate-vectors.json (generated from backend/app/services/
 * run_backdate.py) must give the same `offered`, floor, range, `seg` and checks here. Each
 * check is run bounded (its `failure`) and, where the vector gives one, unbounded (`why`:
 * why the floor term is there).
 */
import { afterAll, describe, expect, it } from 'vitest';

import raw from '../../../../shared/fixtures/run-backdate-vectors.json?raw';
import {
  backdateFloor,
  backdateRange,
  candidate,
  checkBackdate,
  offered,
  type BackdateKind,
} from './backdate';
import { eventFromWire, fold, MAX_RUN_MS } from './fold';
import { formatInstant, parseInstant } from './instant';
import type { FoldTimer, RunEventWire } from './types';

interface WireCheck {
  failure: string | null;
  event_id: string | null;
}
interface Case {
  name: string;
  kind: BackdateKind;
  timer: string;
  events: RunEventWire[];
  now: string;
  alert_floor: string | null;
  expected: {
    offered: boolean;
    floor: string;
    range: [string, string] | null;
    seg: number | null;
    checks: (WireCheck & { at: string; why?: WireCheck })[];
  };
}
interface Vectors {
  meta: { run_id: string; tap_id: string; max_run_ms: number; generator_version: number };
  timer_sets: Record<string, FoldTimer>;
  cases: Case[];
}

const vectors = JSON.parse(raw) as Vectors;
const ran = new Set<string>();

afterAll(() => {
  const missing = vectors.cases.map((c) => c.name).filter((n) => !ran.has(n));
  if (missing.length) throw new Error(`backdate vector cases not run: ${missing.join(', ')}`);
});

const ms = (iso: string) => parseInstant(iso);

describe('backdate vectors (shared with the backend and iOS)', () => {
  it('is generator v1, with unique names and the same limit', () => {
    expect(vectors.meta.generator_version).toBe(1);
    expect(vectors.meta.max_run_ms).toBe(MAX_RUN_MS);
    expect(vectors.cases.length).toBeGreaterThanOrEqual(20);
    const names = vectors.cases.map((c) => c.name);
    expect(new Set(names).size).toBe(names.length);
  });

  it.each(vectors.cases.map((c) => [c.name, c] as const))('%s', (name, c) => {
    const timer = vectors.timer_sets[c.timer];
    if (!timer) throw new Error(`unknown timer set ${c.timer}`);
    const runId = vectors.meta.run_id;
    const events = c.events.map(eventFromWire);
    const now = ms(c.now);
    const alertFloor = c.alert_floor === null ? null : ms(c.alert_floor);
    const state = fold(runId, timer, events);

    expect(offered(c.kind, state)).toBe(c.expected.offered);
    expect(formatInstant(backdateFloor(c.kind, state, events, alertFloor))).toBe(
      formatInstant(ms(c.expected.floor)),
    );
    const range = backdateRange(c.kind, state, events, now, alertFloor);
    expect(range && [range.lo, range.hi]).toEqual(
      c.expected.range && [ms(c.expected.range[0]), ms(c.expected.range[1])],
    );
    for (const check of c.expected.checks) {
      const tap = candidate(c.kind, vectors.meta.tap_id, ms(check.at), state);
      expect(tap.seg).toBe(c.expected.seg);
      const got = checkBackdate(runId, timer, events, tap, now, { alertFloor });
      expect({ at: check.at, ...got }).toEqual({
        at: check.at,
        failure: check.failure,
        event_id: check.event_id,
      });
      // Without the range: `why` when given, else the same answer (a `range` failure with
      // no `why` is one of an empty range, which the check doesn't reach unbounded).
      if (check.why === undefined && check.failure === 'range') continue;
      const why = check.why ?? { failure: check.failure, event_id: check.event_id };
      const unbounded = checkBackdate(runId, timer, events, tap, now, {
        alertFloor,
        bounded: false,
      });
      expect({ at: check.at, ...unbounded }).toEqual({ at: check.at, ...why });
    }
    ran.add(name);
  });
});
