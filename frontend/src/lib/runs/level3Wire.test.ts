/**
 * A run as a server still at API level 3 sends it: none of fold v6's fields
 * (docs/specs/run-epic.md §1.1). The wire mappers read each as its default, so the fold and the
 * screens get a whole state (F2 of the review of https://github.com/Richard-Lynch/quickr/pull/472).
 */
import { describe, expect, it } from 'vitest';

import getRun from '../../../../shared/fixtures/api/getRun.json';
import { eventFromWire, stateFromWire } from './fold';
import type { RunEventWire, RunStateWire } from './types';

const EVENT_KEYS = ['lap_type', 'label', 'kind', 'excluded', 'gap', 'auto'] as const;

function without<T extends object>(value: T, keys: readonly string[]): T {
  return Object.fromEntries(Object.entries(value).filter(([k]) => !keys.includes(k))) as T;
}

describe('a level-3 run on the wire', () => {
  const run = getRun.body;

  it('has the level-4 fields in the fixture (so removing them means something)', () => {
    expect(run.state).toHaveProperty('marks');
    expect(run.state).toHaveProperty('last_activity_at');
    expect(run.events[0]).toHaveProperty('lap_type');
  });

  it('maps a state without marks, last activity and the open segment’s opener', () => {
    const open = run.state.open as RunStateWire['open'];
    const old = {
      ...without(run.state, ['marks', 'last_activity_at']),
      open: open && without(open, ['excluded', 'event_id', 'opened_by']),
      segments: run.state.segments.map((s) => without(s, ['excluded'])),
    } as unknown as RunStateWire;
    const state = stateFromWire(old);
    expect(state.marks).toEqual([]);
    expect(state.last_activity_at).toBeNull();
    expect(state.segments.map((s) => s.excluded)).toEqual(run.state.segments.map(() => false));
    if (state.open) {
      expect(state.open).toMatchObject({ excluded: false, event_id: null, opened_by: null });
    }
  });

  it('maps an event without the level-4 fields as null', () => {
    const old = without(run.events[0] as unknown as RunEventWire, EVENT_KEYS);
    const event = eventFromWire(old);
    for (const key of EVENT_KEYS) expect(event[key]).toBeNull();
  });
});
