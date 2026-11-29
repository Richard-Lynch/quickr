/**
 * The PWA alert planner (timers2.md §9.2, the maths of §9.1's `RunAlertPlan`): the open
 * segment's alerts at `seg_started_at + paused_in_segment + at_ms`, on the server's clock;
 * none while paused or once closed; a missed alert more than 30 s late is dropped.
 */
import { describe, expect, it } from 'vitest';

import { ev, T0 } from '../../test/runs';
import {
  alertFloor,
  alertKeys,
  alertSchedule,
  LATE_DROP_MS,
  nextAlert,
  pastAlerts,
  planAlerts,
  type AlertTimer,
} from './alerts';
import { fold } from './fold';
import type { RunEvent, RunState } from './types';

const S = 1000;

/** The device-checklist `Intervals` timer: `t = 60s`, `Rest` alerts at `t/2` and `t`. */
const TIMER: AlertTimer = {
  steps: [],
  laps: [
    { key: 'run', label: 'Run', alerts: [] },
    {
      key: 'rest',
      label: 'Rest',
      alerts: [
        { key: 'done', label: 'Done', at: 't', at_ms: 60 * S },
        { key: 'half', label: 'Half way', at: 't/2', at_ms: 30 * S },
      ],
    },
  ],
};

const start = ev('r1', 'start', T0);
/** A lap at T0 + 5 s: `Run 1` closes, `Rest 1` (segment 1) opens. */
const lap = ev('l1', 'lap', T0 + 5 * S, { seg: 0 });
const REST_AT = T0 + 5 * S;

function run(events: RunEvent[], timer: AlertTimer = TIMER) {
  const state: RunState = fold('r1', timer, events);
  return { id: 'r1', status: state.status, state };
}

describe('planAlerts', () => {
  it('plans the open lap type’s alerts from the segment start, earliest first', () => {
    const r = run([start, lap]);
    expect(r.state.open?.label).toBe('Rest 1');
    const plan = planAlerts(r, TIMER, REST_AT + S);
    expect(plan.map((a) => [a.key, a.at, a.label, a.segment])).toEqual([
      ['half', REST_AT + 30 * S, 'Half way', 'Rest 1'],
      ['done', REST_AT + 60 * S, 'Done', 'Rest 1'],
    ]);
    expect(plan[0]?.id).toBe('r1.1.half');
  });

  it('never plans an alert at the segment start (at_ms <= 0), as iOS never schedules it (P3-8)', () => {
    const zero: AlertTimer = {
      steps: [],
      laps: [
        { key: 'run', label: 'Run', alerts: [] },
        {
          key: 'rest',
          label: 'Rest',
          alerts: [
            { key: 'now', label: 'Now', at: '0s', at_ms: 0 },
            { key: 'tt', label: 'T minus t', at: 't-t', at_ms: 0 },
            { key: 'half', label: 'Half way', at: 't/2', at_ms: 30 * S },
          ],
        },
      ],
    };
    const r = run([start, lap], zero);
    // Neither at the instant the segment opens nor within the 30 s late window after it.
    expect(planAlerts(r, zero, REST_AT - 1).map((a) => a.key)).toEqual(['half']);
    expect(planAlerts(r, zero, REST_AT + S, LATE_DROP_MS + 1).map((a) => a.key)).toEqual(['half']);
    expect(alertSchedule([{ run: r, timer: zero }], REST_AT, new Set()).due).toEqual([]);
  });

  it('plans nothing for a lap type with no alerts', () => {
    expect(planAlerts(run([start]), TIMER, T0 + S)).toEqual([]);
  });

  it('shifts by the time paused in the segment, and none while paused', () => {
    const pause = ev('p1', 'pause', REST_AT + 10 * S);
    const paused = run([start, lap, pause]);
    expect(planAlerts(paused, TIMER, REST_AT + 15 * S)).toEqual([]);
    expect(nextAlert(paused, TIMER, REST_AT + 15 * S)).toBeNull();
    const resumed = run([
      start,
      lap,
      pause,
      ev('u1', 'resume', REST_AT + 20 * S, { pause_id: 'p1' }),
    ]);
    expect(planAlerts(resumed, TIMER, REST_AT + 21 * S).map((a) => a.at)).toEqual([
      REST_AT + 40 * S,
      REST_AT + 70 * S,
    ]);
  });

  it('counts only the part of a pause inside the open segment', () => {
    // Paused across the lap: the pause before the segment opened doesn't shift it.
    const events = [
      start,
      ev('p1', 'pause', T0 + 2 * S),
      ev('u1', 'resume', T0 + 4 * S, { pause_id: 'p1' }),
      lap,
    ];
    expect(planAlerts(run(events), TIMER, REST_AT + S).map((a) => a.at)).toEqual([
      REST_AT + 30 * S,
      REST_AT + 60 * S,
    ]);
  });

  it('plans none once the run is closed', () => {
    const stopped = run([start, lap, ev('x', 'stop', REST_AT + 10 * S)]);
    expect(stopped.state.open).toBeNull();
    expect(planAlerts(stopped, TIMER, REST_AT + 11 * S)).toEqual([]);
  });

  it('skips an alert the server hasn’t evaluated (no at_ms)', () => {
    const timer: AlertTimer = {
      steps: [],
      laps: [{ key: 'rest', label: 'Rest', alerts: [{ key: 'a', label: 'A', at: 't' }] }],
    };
    expect(planAlerts(run([start], timer), timer, T0 + S)).toEqual([]);
  });

  it('plans a step’s alerts', () => {
    const timer: AlertTimer = {
      steps: [
        {
          key: 'warm',
          label: 'Warm up',
          alerts: [{ key: 'go', label: 'Go', at: '1m', at_ms: 60 * S }],
        },
      ],
      laps: [],
    };
    const plan = planAlerts(run([start], timer), timer, T0 + S);
    expect(plan.map((a) => [a.id, a.at, a.segment])).toEqual([['r1.0.go', T0 + 60 * S, 'Warm up']]);
  });

  it('keeps instants down to `now - grace`, later ones only by default', () => {
    const r = run([start, lap]);
    const now = REST_AT + 45 * S;
    expect(planAlerts(r, TIMER, now).map((a) => a.key)).toEqual(['done']);
    expect(planAlerts(r, TIMER, now, LATE_DROP_MS).map((a) => a.key)).toEqual(['half', 'done']);
    expect(nextAlert(r, TIMER, now)?.key).toBe('done');
  });
});

describe('alertSchedule', () => {
  const sources = [{ run: run([start, lap]), timer: TIMER }];

  it('waits for the next alert', () => {
    const s = alertSchedule(sources, REST_AT + S, new Set());
    expect(s.due).toEqual([]);
    expect(s.next?.key).toBe('half');
  });

  it('is due at its instant, and passes on once fired', () => {
    const at = REST_AT + 30 * S;
    const s = alertSchedule(sources, at, new Set());
    expect(s.due.map((a) => a.key)).toEqual(['half']);
    expect(s.next?.key).toBe('done');
    const after = alertSchedule(sources, at, new Set(s.due.flatMap(alertKeys)));
    expect(after.due).toEqual([]);
  });

  it('drops an alert more than 30 s late, keeps one 30 s late or less', () => {
    // Back at 65 s of Rest 1: "Half way" is 35 s late (dropped), "Done" 5 s late (due).
    const s = alertSchedule(sources, REST_AT + 65 * S, new Set());
    expect(s.due.map((a) => a.key)).toEqual(['done']);
    expect(s.next).toBeNull();
    // Exactly 30 s late still fires.
    expect(alertSchedule(sources, REST_AT + 60 * S, new Set()).due.map((a) => a.key)).toEqual([
      'half',
      'done',
    ]);
  });

  it('takes the earliest next alert over every run', () => {
    const other = {
      id: 'r2',
      ...(() => {
        const state = fold('r2', TIMER, [
          ev('r2', 'start', T0),
          ev('l2', 'lap', T0 + S, { seg: 0 }),
        ]);
        return { status: state.status, state };
      })(),
    };
    const s = alertSchedule([...sources, { run: other, timer: TIMER }], REST_AT + S, new Set());
    expect(s.next?.id).toBe('r2.1.half');
  });

  it('knows a fired alert by any of its run’s ids (a merged run’s alias)', () => {
    const at = REST_AT + 30 * S;
    const merged = { run: { ...run([start, lap]), id: 'r9', aliases: ['r1'] }, timer: TIMER };
    const fired = alertSchedule(sources, at, new Set()).due.flatMap(alertKeys);
    expect(alertSchedule([merged], at, new Set(fired)).due).toEqual([]);
  });

  it('re-arms when another segment opens in its place (a removed lap reopens an earlier one)', () => {
    const at = REST_AT + 30 * S;
    const fired = alertSchedule(sources, at, new Set()).due.flatMap(alertKeys);
    // Another opener (l0), not l1 moved: the fired record is by opener (lap-move.md §3.6).
    const moved = { run: run([start, ev('l0', 'lap', REST_AT - S, { seg: 0 })]), timer: TIMER };
    expect(alertSchedule([moved], at - S, new Set(fired)).due.map((a) => a.key)).toEqual(['half']);
  });

  it('skips a run with no timer known', () => {
    expect(alertSchedule([{ run: run([start, lap]), timer: null }], REST_AT, new Set())).toEqual({
      due: [],
      next: null,
    });
  });
});

// lap-move.md §2.4 "Alerts [pwa]": a backdated Lap/Next records the new segment's past alerts
// as fired; Pause earlier… can't go back past an alert (`alert_floor`).
describe('backdated taps', () => {
  /** Rest 1 opened 40 s ago by a backdated lap: Half way (30 s) is past, Done (60 s) isn't. */
  const NOW = REST_AT + 40 * S;

  it('pastAlerts: the new segment’s alerts at or before the confirm instant', () => {
    const r = run([start, lap]);
    expect(pastAlerts(r, TIMER, NOW).map((a) => [a.key, a.at])).toEqual([
      ['half', REST_AT + 30 * S],
    ]);
    // At exactly its instant it is past too ("at or before").
    expect(pastAlerts(r, TIMER, REST_AT + 30 * S).map((a) => a.key)).toEqual(['half']);
    expect(pastAlerts(r, TIMER, REST_AT + 30 * S - 1)).toEqual([]);
  });

  it('recording pastAlerts as fired leaves the catch-up nothing to fire late', () => {
    const r = run([start, lap]);
    const before = alertSchedule([{ run: r, timer: TIMER }], NOW, new Set());
    // Without the record, Half way is 10 s late: inside the 30 s catch-up, it would fire.
    expect(before.due.map((a) => a.key)).toEqual(['half']);
    const fired = new Set(pastAlerts(r, TIMER, NOW).flatMap(alertKeys));
    const after = alertSchedule([{ run: r, timer: TIMER }], NOW, fired);
    expect(after.due).toEqual([]);
    expect(after.next?.key).toBe('done');
  });

  it('pastAlerts while paused counts active time up to the confirm instant', () => {
    // Paused 10 s into Rest 1, for 30 s: Half way (30 s active) isn't past; at 25 s active
    // nothing is. Resumed later, Half way stays unrecorded and fires on time.
    const paused = run([start, lap, ev('p1', 'pause', REST_AT + 10 * S)]);
    expect(pastAlerts(paused, TIMER, NOW)).toEqual([]);
    // Paused 35 s in: Half way had passed before the pause.
    const late = run([start, lap, ev('p1', 'pause', REST_AT + 35 * S)]);
    expect(pastAlerts(late, TIMER, NOW).map((a) => a.key)).toEqual(['half']);
  });

  it('alertFloor: the latest open-segment alert instant at or before now, else null', () => {
    const r = run([start, lap]);
    expect(alertFloor(r, TIMER, REST_AT + 20 * S)).toBeNull();
    expect(alertFloor(r, TIMER, NOW)).toBe(REST_AT + 30 * S);
    expect(alertFloor(r, TIMER, REST_AT + 70 * S)).toBe(REST_AT + 60 * S);
    // Shifted by a closed pause in the segment, as planAlerts shifts it.
    const resumed = run([
      start,
      lap,
      ev('p1', 'pause', REST_AT + 10 * S),
      ev('u1', 'resume', REST_AT + 20 * S, { pause_id: 'p1' }),
    ]);
    expect(alertFloor(resumed, TIMER, NOW + 5 * S)).toBe(REST_AT + 40 * S);
    // An untyped lap (no alerts): none.
    expect(alertFloor(run([start]), TIMER, NOW)).toBeNull();
  });
});

// lap-move.md §3.6: a fired alert is remembered by (run, opener, key), so a move of the open
// segment's start can't fire it twice, and a move earlier records what is now past.
describe('move-proof fired record', () => {
  const move = (id: string, at: number, to: number) => ev(id, 'move', at, { target: 'l1', to });

  it('a later move of the open segment’s start doesn’t re-fire an alert that fired', () => {
    const at = REST_AT + 30 * S;
    const before = [{ run: run([start, lap]), timer: TIMER }];
    const fired = alertSchedule(before, at, new Set()).due.flatMap(alertKeys);
    expect(fired).toEqual(['r1.l1.half']);
    // Rest 1's start moved 10 s later: Half way's instant is now REST_AT + 40 s.
    const moved = run([start, lap, move('m1', at + S, REST_AT + 10 * S)]);
    expect(moved.state.open?.started_at).toBe(REST_AT + 10 * S);
    const src = [{ run: moved, timer: TIMER }];
    expect(alertSchedule(src, REST_AT + 40 * S, new Set(fired)).due).toEqual([]);
    // Without the record it would fire again: the record is what holds it.
    expect(alertSchedule(src, REST_AT + 40 * S, new Set()).due.map((a) => a.key)).toEqual(['half']);
  });

  it('moving it earlier marks the alerts now at or before the confirm as fired', () => {
    // At REST_AT + 28 s nothing has fired; Rest 1's start moves 4 s earlier (to T0 + 1 s), so
    // Half way is at T0 + 31 s: 2 s past, inside the 30 s catch-up.
    const now = REST_AT + 28 * S;
    const moved = run([start, lap, move('m1', now, REST_AT - 4 * S)]);
    const src = [{ run: moved, timer: TIMER }];
    expect(alertSchedule(src, now, new Set()).due.map((a) => a.key)).toEqual(['half']);
    const past = pastAlerts(moved, TIMER, now);
    expect(past.flatMap(alertKeys)).toEqual(['r1.l1.half']);
    const after = alertSchedule(src, now, new Set(past.flatMap(alertKeys)));
    expect(after.due).toEqual([]);
    expect(after.next?.key).toBe('done');
  });

  it('segment 0 is known by the run’s start', () => {
    const plan = planAlerts(
      run([start], { steps: [{ key: 's', label: 'S', alerts: TIMER.laps?.[1]?.alerts ?? [] }] }),
      { steps: [{ key: 's', label: 'S', alerts: TIMER.laps?.[1]?.alerts ?? [] }] },
      T0,
    );
    expect(plan.flatMap(alertKeys)).toEqual(['r1.start.half', 'r1.start.done']);
  });
});
