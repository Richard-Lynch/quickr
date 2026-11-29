/**
 * Moving boundaries on the PWA (lap-move.md §3.3, §3.5): the windows a Move sheet offers
 * (`moveTargets`), the queued `move` (`moveRun`), the local view and an entry's projection.
 * The fold itself is judged by the shared vectors (`runFold.vectors.test.ts`).
 */
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { RunOut } from '../../client';
import { CTX, LAP_CTX, T0, entryOf, ev, runItem, serverRun } from '../../test/runs';
import { OUTBOX_KINDS, type RunEventPayload } from '../outbox/kinds';
import { createOutbox } from '../outbox/outbox';
import { memoryOutboxStore } from '../outbox/store';
import type { OutboxItem } from '../outbox/types';
import { MoveRefused, moveRun, moveSource, moveWindows, type RunTapDeps } from './actions';
import { memoryAckedStore, setAckedStore } from './acked';
import type { PlannedAlert } from './alerts';
import { fold, moveTargetOf, moveTargets } from './fold';
import { parseInstant } from './instant';
import { hasQueuedMove, localRuns, projectedEntryTiming, queuedEventsOf } from './localView';
import type { RunEvent } from './types';

const S = 1000;
const start = ev('r1', 'start', T0);
const move = (id: string, at: number, target: string, to: number) =>
  ev(id, 'move', at, { target, to });

beforeEach(() => {
  setAckedStore(memoryAckedStore());
});

describe('moveTargets: the windows (pass 3’s window, capped at now)', () => {
  const laps = [
    start,
    ev('l1', 'lap', T0 + 60 * S, { seg: 0 }),
    ev('l2', 'lap', T0 + 120 * S, { seg: 1 }),
  ];

  it('a boundary moves strictly between its neighbours, the open one up to now', () => {
    const now = T0 + 150 * S;
    const targets = moveTargets('r1', laps, now);
    expect(targets.map((t) => [t.target, t.kind, t.index, t.at, t.lo, t.hi])).toEqual([
      ['l1', 'boundary', 1, T0 + 60 * S, T0, T0 + 120 * S],
      ['l2', 'boundary', 2, T0 + 120 * S, T0 + 60 * S, now + 1],
    ]);
    // Inclusive bounds in whole ms: lo < to < hi, and to <= now.
    expect(moveTargetOf(targets, 'L2')).toMatchObject({ min: T0 + 60 * S + 1, max: now });
    // The run's start, a stop and a skip are never targets.
    expect(moveTargetOf(targets, 'r1')).toBeNull();
  });

  it('is judged after the moves before it (each against the instants the last left)', () => {
    const moved = [...laps, move('m1', T0 + 130 * S, 'l1', T0 + 30 * S)];
    const l2 = moveTargetOf(moveTargets('r1', moved, T0 + 150 * S), 'l2');
    expect(l2?.lo).toBe(T0 + 30 * S);
    expect(moveTargetOf(moveTargets('r1', moved, T0 + 150 * S), 'l1')?.at).toBe(T0 + 30 * S);
  });

  it('pause edges a user tap made are movable; the start bounded by the run, the end by now', () => {
    const events = [
      start,
      ev('p1', 'pause', T0 + 30 * S),
      ev('u1', 'resume', T0 + 40 * S, { pause_id: 'p1' }),
      ev('p2', 'pause', T0 + 70 * S),
    ];
    const now = T0 + 90 * S;
    const t = moveTargets('r1', events, now).map((x) => [x.target, x.kind, x.index, x.lo, x.hi]);
    expect(t).toEqual([
      ['p1', 'pause_start', 0, T0, T0 + 40 * S],
      ['u1', 'pause_end', 0, T0 + 30 * S, T0 + 70 * S],
      // The open pause: its start, up to now (no end yet).
      ['p2', 'pause_start', 1, T0 + 40 * S, now + 1],
    ]);
  });

  it('gap-wall: no boundary moves into, out of or across a stopped gap', () => {
    // Stopped 1:00–1:40 elsewhere, then reopened: the gap is a wall.
    const events = [
      start,
      ev('l1', 'lap', T0 + 10 * S, { seg: 0 }),
      ev('s1', 'stop', T0 + 60 * S),
      ev('o1', 'reopen', T0 + 100 * S, { target: 's1' }),
      ev('l2', 'lap', T0 + 130 * S, { seg: 1 }),
    ];
    const targets = moveTargets('r1', events, T0 + 200 * S);
    expect(moveTargetOf(targets, 'l1')).toMatchObject({ lo: T0, hi: T0 + 60 * S });
    expect(moveTargetOf(targets, 'l2')).toMatchObject({ lo: T0 + 100 * S });
    // The gap's own edges (the stop and the reopen) are not targets.
    expect(moveTargetOf(targets, 's1')).toBeNull();
    expect(moveTargetOf(targets, 'o1')).toBeNull();
  });

  it('provenance-not-owner: a pause a gap took over is moved by its user pause, not its owner', () => {
    // p1 paused, stopped while paused (the gap s1 takes p1 over), reopened, resumed u1.
    const events = [
      start,
      ev('p1', 'pause', T0 + 30 * S),
      ev('s1', 'stop', T0 + 60 * S),
      ev('o1', 'reopen', T0 + 90 * S, { target: 's1' }),
      ev('s2', 'stop', T0 + 120 * S),
    ];
    const state = fold('r1', { steps: [] }, events);
    expect(state.pauses[0]).toMatchObject({ id: 's1', start_id: 'p1', end_id: null });
    const targets = moveTargets('r1', events, T0 + 150 * S);
    // Its start moves (below the gap's S.at), by p1; its owner s1 names nothing.
    expect(moveTargetOf(targets, 'p1')).toMatchObject({
      kind: 'pause_start',
      lo: T0,
      hi: T0 + 60 * S,
    });
    expect(moveTargetOf(targets, 's1')).toBeNull();
    const byOwner = fold('r1', { steps: [] }, [
      ...events,
      move('m1', T0 + 150 * S, 's1', T0 + 20 * S),
    ]);
    expect(byOwner.effects.m1).toEqual({ effect: 'void', reason: 'no_target' });
    const byStart = fold('r1', { steps: [] }, [
      ...events,
      move('m1', T0 + 150 * S, 'p1', T0 + 20 * S),
    ]);
    expect(byStart.effects.m1).toEqual({ effect: 'applied', reason: null });
    expect(byStart.pauses[0]?.start).toBe(T0 + 20 * S);
  });

  it('strict-window: a move onto a neighbour is out_of_range; one ms inside applies', () => {
    const onto = fold('r1', { steps: [] }, [...laps, move('m1', T0 + 130 * S, 'l2', T0 + 60 * S)]);
    expect(onto.effects.m1).toEqual({ effect: 'void', reason: 'out_of_range' });
    const inside = fold('r1', { steps: [] }, [
      ...laps,
      move('m1', T0 + 130 * S, 'l2', T0 + 60 * S + 1),
    ]);
    expect(inside.effects.m1).toEqual({ effect: 'applied', reason: null });
  });

  it('doesn’t depend on the timer (an entry’s run whose version isn’t known here)', () => {
    const events = [
      start,
      ev('n1', 'next', T0 + 50 * S, { seg: 0 }),
      ev('l1', 'lap', T0 + 80 * S, { seg: 1 }),
    ];
    expect(moveTargets('r1', events, T0 + 99 * S, { steps: CTX.steps ?? [] })).toEqual(
      moveTargets('r1', events, T0 + 99 * S),
    );
  });
});

function setup(server: RunOut[] = [], now = T0 + 150 * S) {
  const outbox = createOutbox({
    kinds: OUTBOX_KINDS,
    store: memoryOutboxStore(),
    channelName: null,
    fetch: () => Promise.reject(new Error('offline')),
  });
  const deps: RunTapDeps = { outbox, serverRuns: () => server, now: () => now, offset: () => 0 };
  const queued = async () => (await outbox.list()) as OutboxItem<RunEventPayload>[];
  return { outbox, deps, queued };
}

describe('moveRun', () => {
  const lapEvents: RunEvent[] = [
    start,
    ev('l1', 'lap', T0 + 60 * S, { seg: 0 }),
    ev('l2', 'lap', T0 + 120 * S, { seg: 1 }),
  ];

  it('queues a move stamped now, with its target and to', async () => {
    const { deps, queued } = setup([serverRun('r1', lapEvents, { timer: { steps: [] } })]);
    const item = await moveRun(deps, 'r1', LAP_CTX, 'L1', T0 + 45 * S);
    expect(item?.payload).toMatchObject({
      run_id: 'r1',
      event: {
        type: 'move',
        at: '2026-10-24T08:02:30Z',
        target: 'l1',
        to: '2026-10-24T08:00:45Z',
      },
    });
    expect(await queued()).toHaveLength(1);
  });

  it('refuses a to outside the window at the confirm, and queues nothing', async () => {
    const { deps, queued } = setup([serverRun('r1', lapEvents, { timer: { steps: [] } })]);
    // Onto the neighbour (strict), past now, and a target that can't move.
    await expect(moveRun(deps, 'r1', LAP_CTX, 'l2', T0 + 60 * S)).rejects.toBeInstanceOf(
      MoveRefused,
    );
    await expect(moveRun(deps, 'r1', LAP_CTX, 'l2', T0 + 151 * S)).rejects.toBeInstanceOf(
      MoveRefused,
    );
    const refused = await moveRun(deps, 'r1', LAP_CTX, 'r1', T0 + 10 * S).catch((e: unknown) => e);
    expect(refused).toBeInstanceOf(MoveRefused);
    expect((refused as MoveRefused).window).toBeNull();
    expect(await queued()).toEqual([]);
  });

  it('a live move earlier hands the open segment’s now-past alerts to recordFired', async () => {
    const alerts = [
      { key: 'half', label: 'Half way', at: '30s', at_ms: 30 * S },
      { key: 'done', label: 'Done', at: '90s', at_ms: 90 * S },
    ];
    const ctx = {
      ...LAP_CTX,
      laps: [
        { key: 'run', label: 'Run' },
        { key: 'rest', label: 'Rest', alerts },
      ],
    };
    // Rest 1 opened by l1 at T0 + 120 s; at T0 + 140 s it moves to T0 + 100 s: Half way
    // (T0 + 130 s) is past.
    const events = [start, ev('l1', 'lap', T0 + 120 * S, { seg: 0 })];
    const { deps } = setup(
      [serverRun('r1', events, { timer: { steps: [], laps: ctx.laps } })],
      T0 + 140 * S,
    );
    const recordFired = vi.fn<(a: PlannedAlert[]) => void>();
    await moveRun(deps, 'r1', ctx, 'l1', T0 + 100 * S, { recordFired });
    expect(recordFired).toHaveBeenCalledTimes(1);
    expect(recordFired.mock.calls[0]?.[0].map((a) => [a.key, a.opener])).toEqual([['half', 'l1']]);
  });

  it('from an entry: needs the fetched run’s events; null without them', async () => {
    const stopped = [...lapEvents, ev('s1', 'stop', T0 + 200 * S)];
    const fetched = serverRun('r1', stopped, { timer: { steps: [] } });
    const { deps, queued } = setup([], T0 + 300 * S);
    expect(await moveRun(deps, 'r1', LAP_CTX, 'l2', T0 + 150 * S)).toBeNull();
    const item = await moveRun(deps, 'r1', LAP_CTX, 'l2', T0 + 150 * S, { fetched });
    expect(item?.payload.event).toMatchObject({ type: 'move', target: 'l2' });
    // Its at is after the run's end (a late merge), and its to inside the window.
    expect(parseInstant(item?.payload.event.at ?? '')).toBe(T0 + 300 * S);
    // A second move of the same lap is judged against the first, queued one.
    await expect(
      moveRun(deps, 'r1', LAP_CTX, 'l1', T0 + 150 * S, { fetched }),
    ).rejects.toBeInstanceOf(MoveRefused);
    expect(await queued()).toHaveLength(1);
  });
});

describe('the local view and the entry projection', () => {
  const lapEvents: RunEvent[] = [
    start,
    ev('l1', 'lap', T0 + 60 * S, { seg: 0 }),
    ev('l2', 'lap', T0 + 120 * S, { seg: 1 }),
  ];
  const queuedMove = (target: string, to: number, at = T0 + 300 * S) =>
    runItem('move', { id: 'm1', run: 'r1', at, target, to, steps: [] });

  it('a queued move folds into the live view at once', () => {
    const server = serverRun('r1', lapEvents, { timer: { steps: [] } });
    const [run] = localRuns([server], [queuedMove('l2', T0 + 100 * S, T0 + 150 * S)]);
    expect(run?.state.segments.map((x) => x.ended_at)).toEqual([T0 + 60 * S, T0 + 100 * S]);
    expect(run?.state.open?.started_at).toBe(T0 + 100 * S);
    expect(run?.state.effects.m1).toEqual({ effect: 'applied', reason: null });
  });

  it('an entry’s timing is re-projected by a fold of its fetched events and the queued move', () => {
    const stopped = [...lapEvents, ev('s1', 'stop', T0 + 200 * S)];
    const entry = entryOf('r1', stopped, { steps: [] });
    const fetched = serverRun('r1', stopped, { timer: { steps: [] } });
    const items = [queuedMove('l2', T0 + 100 * S)];
    const p = projectedEntryTiming(entry, items, fetched);
    expect(p.pending).toBe(true);
    expect(p.timing.segments.map((x) => [x.label, x.started_at, x.ended_at, x.active_ms])).toEqual([
      ['Lap 1', T0, T0 + 60 * S, 60 * S],
      ['Lap 2', T0 + 60 * S, T0 + 100 * S, 40 * S],
      ['Lap 3', T0 + 100 * S, T0 + 200 * S, 100 * S],
    ]);
    // Without the events: the times stay, the pending mark shows.
    expect(projectedEntryTiming(entry, items)).toEqual({ timing: entry.timing, pending: true });
    expect(hasQueuedMove(items, 'R1')).toBe(true);
    expect(queuedEventsOf(items, 'r1').map((e) => [e.type, e.to])).toEqual([
      ['move', T0 + 100 * S],
    ]);
    // A failed move is the sync sheet's, not the projection's.
    const failed = [{ ...items[0], status: 'failed' } as OutboxItem];
    expect(projectedEntryTiming(entry, failed, fetched)).toEqual({
      timing: entry.timing,
      pending: false,
    });
  });

  it('the projection keeps labels, lap types and ids, and recomputes paused time', () => {
    const events = [
      start,
      ev('l1', 'lap', T0 + 60 * S, { seg: 0 }),
      ev('p1', 'pause', T0 + 90 * S),
      ev('u1', 'resume', T0 + 110 * S, { pause_id: 'p1' }),
      ev('s1', 'stop', T0 + 200 * S),
    ];
    const timer = { steps: [], laps: LAP_CTX.laps ?? [] };
    const entry = entryOf('r1', events, timer);
    const fetched = serverRun('r1', events, { timer });
    // The pause's start moves before the lap: 10 s of it now falls in Run 1.
    const items = [queuedMove('p1', T0 + 50 * S)];
    const p = projectedEntryTiming(entry, items, fetched);
    const want = entryOf('r1', [...events, move('m1', T0 + 300 * S, 'p1', T0 + 50 * S)], timer);
    expect(p.timing).toEqual(want.timing);
    expect(p.timing.segments.map((x) => [x.label, x.lap_type, x.paused_ms])).toEqual([
      ['Run 1', 'run', 10 * S],
      ['Rest 1', 'rest', 50 * S],
    ]);
  });

  it('moveSource: the local view’s run, else the fetched one; none without either', () => {
    const server = serverRun('r1', lapEvents, { timer: { steps: [] } });
    const runs = localRuns([server], []);
    expect(moveSource(runs, [], 'r1', null)?.open).toBe(true);
    expect(moveSource([], [], 'r1', null)).toBeNull();
    const fromEntry = moveSource([], [queuedMove('l2', T0 + 100 * S)], 'r1', server);
    expect(fromEntry?.events.map((e) => e.id)).toEqual(['r1', 'l1', 'l2', 'm1']);
    expect(
      moveWindows(fromEntry ?? { runId: 'r1', events: [], aliases: [], open: false }, T0 + 400 * S),
    ).not.toEqual([]);
  });
});

describe('Codex r1 fixes', () => {
  it('the entry projection judges a move with the queued removes (room a removed lap left)', () => {
    const events = [
      start,
      ev('l1', 'lap', T0 + 60 * S, { seg: 0 }),
      ev('l2', 'lap', T0 + 120 * S, { seg: 1 }),
      ev('s1', 'stop', T0 + 200 * S),
    ];
    const entry = entryOf('r1', events, { steps: [] });
    const fetched = serverRun('r1', events, { timer: { steps: [] } });
    // Remove l1, then move l2 to 0:30 (inside l1's old place): valid once l1 is gone.
    const remove = runItem('remove', {
      id: 'x1',
      run: 'r1',
      at: T0 + 300 * S,
      target: 'l1',
      steps: [],
    });
    const mv = runItem('move', {
      id: 'm1',
      run: 'r1',
      at: T0 + 301 * S,
      target: 'l2',
      to: T0 + 30 * S,
      steps: [],
    });
    const p = projectedEntryTiming(entry, [remove, mv], fetched);
    const want = entryOf(
      'r1',
      [
        ...events,
        ev('x1', 'remove', T0 + 300 * S, { target: 'l1' }),
        move('m1', T0 + 301 * S, 'l2', T0 + 30 * S),
      ],
      { steps: [] },
    );
    expect(p.timing).toEqual(want.timing);
    expect(p.timing.segments.map((x) => x.ended_at)).toEqual([T0 + 30 * S, T0 + 200 * S]);
  });

  it('a live move shows at once on a run whose pinned steps aren’t known here', () => {
    const server = serverRun(
      'r1',
      [
        start,
        ev('n1', 'next', T0 + 60 * S, { seg: 0 }),
        ev('n2', 'next', T0 + 120 * S, { seg: 1 }),
      ],
      { timer: { steps: CTX.steps ?? [] } },
    );
    const mv = runItem('move', {
      id: 'm1',
      run: 'r1',
      at: T0 + 150 * S,
      target: 'n2',
      to: T0 + 100 * S,
      steps: null,
    });
    const [run] = localRuns([server], [mv]);
    expect(run?.steps).toBeNull();
    // The server's labels, the moved instants.
    expect(run?.state.segments.map((x) => [x.label, x.ended_at])).toEqual([
      ['Shower', T0 + 60 * S],
      ['Breakfast', T0 + 100 * S],
    ]);
    expect(run?.state.open?.started_at).toBe(T0 + 100 * S);
    expect(run?.state.effects.m1).toEqual({ effect: 'applied', reason: null });
  });

  it('a resume of a server pause whose start was moved applies (steps not known here)', () => {
    const server = serverRun(
      'r1',
      [start, ev('p1', 'pause', T0 + 60 * S), move('m0', T0 + 70 * S, 'p1', T0 + 50 * S)],
      { timer: { steps: CTX.steps ?? [] } },
    );
    expect(server.state.paused_since).not.toBe(server.events[1]?.at);
    const resume = runItem('resume', {
      id: 'u1',
      run: 'r1',
      at: T0 + 90 * S,
      pause_id: 'p1',
      steps: null,
    });
    const [run] = localRuns([server], [resume]);
    expect(run?.status).toBe('running');
    expect(run?.state.pauses).toEqual([
      { start: T0 + 50 * S, end: T0 + 90 * S, id: 'p1', start_id: 'p1', end_id: 'u1' },
    ]);
  });
});
