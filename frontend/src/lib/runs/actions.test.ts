import { beforeEach, describe, expect, it } from 'vitest';

import type { RunOut } from '../../client';
import {
  CTX,
  LAP_CTX,
  LAPS,
  T0,
  entryOf,
  entryPayload,
  ev,
  runEventResult,
  serverRun,
} from '../../test/runs';
import { OUTBOX_KINDS, type RunEventPayload } from '../outbox/kinds';
import { createOutbox } from '../outbox/outbox';
import { memoryOutboxStore } from '../outbox/store';
import type { OutboxItem } from '../outbox/types';
import {
  BackdateRefused,
  backdateWindow,
  RunVersionMismatch,
  startRun,
  tapRun,
  type RunContext,
  type RunTapDeps,
} from './actions';
import type { PlannedAlert } from './alerts';
import { ackedItems, memoryAckedStore, setAckedStore } from './acked';
import { parseInstant } from './instant';
import { localRuns, runById } from './localView';

beforeEach(() => {
  setAckedStore(memoryAckedStore());
});

function setup(
  server: RunOut[] = [],
  clock = { now: T0, offset: 0 },
  fetch: typeof globalThis.fetch = () => Promise.reject(new Error('offline')),
) {
  const outbox = createOutbox({
    kinds: OUTBOX_KINDS,
    store: memoryOutboxStore(),
    channelName: null,
    fetch,
  });
  const deps: RunTapDeps = {
    outbox,
    serverRuns: () => server,
    now: () => clock.now,
    offset: () => clock.offset,
  };
  // In tap order: taps within one millisecond share `created_at`; their `at`s are clamped.
  const queued = async () =>
    ((await outbox.list()) as OutboxItem<RunEventPayload>[]).sort(
      (a, b) => atOf(a.payload.event) - atOf(b.payload.event),
    );
  const events = async () => (await queued()).map((i) => i.payload.event);
  return { outbox, deps, clock, queued, events };
}

const atOf = (e: { at: string }) => parseInstant(e.at);

describe('startRun', () => {
  it('enqueues a start, id = run id, stamped with the server offset', async () => {
    const { deps, queued, clock } = setup();
    clock.offset = -1500;
    const r = await startRun(deps, CTX, { id: 'R1' });
    expect(r).toEqual({ runId: 'r1', started: true });
    const [item] = await queued();
    expect(item?.id).toBe('r1');
    expect(item?.payload).toMatchObject({
      run_id: 'r1',
      topic: CTX.topic,
      steps: CTX.steps,
      makes_entry: false,
      event: { type: 'start', topic_id: 'topic-1', version: 1, at: '2026-10-24T07:59:58.500000Z' },
    });
  });

  it('never enqueues a second start: the tap routes to the open run', async () => {
    const { deps, queued } = setup();
    const first = await startRun(deps, CTX);
    expect(await startRun(deps, CTX)).toEqual({ runId: first.runId, started: false });
    expect(await queued()).toHaveLength(1);
  });

  it('two racing starts enqueue one', async () => {
    const { deps, queued } = setup();
    const [a, b] = await Promise.all([startRun(deps, CTX), startRun(deps, CTX)]);
    expect(await queued()).toHaveLength(1);
    expect(b.runId).toBe(a.runId);
  });

  it("routes to a server run of the topic (another device's)", async () => {
    const { deps, queued } = setup([serverRun('r0', [ev('r0', 'start', T0 - 5000)])]);
    expect(await startRun(deps, CTX)).toEqual({ runId: 'r0', started: false });
    expect(await queued()).toHaveLength(0);
  });

  it('a finishing run is not open: a new start is allowed', async () => {
    const finishing = serverRun('r0', [ev('r0', 'start', T0 - 5000), ev('s0', 'stop', T0 - 1000)], {
      status: 'finishing',
    });
    const { deps } = setup([finishing]);
    expect((await startRun(deps, CTX)).started).toBe(true);
  });
});

describe('tapRun', () => {
  it('fills seg, step and pause_id from the local view', async () => {
    const { deps, events, queued, clock } = setup();
    const { runId } = await startRun(deps, CTX);
    clock.now += 1000;
    await tapRun(deps, runId, CTX, 'next');
    await tapRun(deps, runId, CTX, 'skip');
    await tapRun(deps, runId, CTX, 'pause');
    await tapRun(deps, runId, CTX, 'resume');
    await tapRun(deps, runId, CTX, 'lap');
    const [, next, skip, pause, resume, lap] = await events();
    expect(next).toMatchObject({ type: 'next', seg: 0 });
    // On "breakfast" now: skipping it relabels the open segment (no seg change).
    expect(skip).toMatchObject({ type: 'skip', seg: 1, step: 'breakfast' });
    expect(pause?.type).toBe('pause');
    const pauseItem = (await queued())[3];
    expect(resume).toMatchObject({ type: 'resume', pause_id: pauseItem?.id });
    expect(lap).toMatchObject({ type: 'lap', seg: 1 });
  });

  it("clamps each tap to just after the run's latest at, even when the offset jumps back", async () => {
    const { deps, events, clock } = setup();
    const { runId } = await startRun(deps, CTX);
    // No time passes, then the offset jumps 10 s back.
    await tapRun(deps, runId, CTX, 'next');
    clock.offset = -10_000;
    await tapRun(deps, runId, CTX, 'lap');
    const ats = (await events()).map(atOf);
    expect(ats).toEqual([T0, T0 + 1, T0 + 2]);
  });

  it("clamps after the server's events too", async () => {
    const server = serverRun('r1', [
      ev('r1', 'start', T0),
      ev('n1', 'next', T0 + 5000, { seg: 0 }),
    ]);
    const { deps, events } = setup([server]);
    await tapRun(deps, 'r1', CTX, 'lap');
    expect((await events()).map(atOf)).toEqual([T0 + 5001]);
    expect((await events())[0]).toMatchObject({ seg: 1 });
  });

  it('returns null with nothing to target', async () => {
    const { deps, queued } = setup();
    expect(await tapRun(deps, 'nope', CTX, 'next')).toBeNull();
    const { runId } = await startRun(deps, CTX);
    expect(await tapRun(deps, runId, CTX, 'resume')).toBeNull(); // not paused
    expect(await tapRun(deps, runId, CTX, 'finish')).toBeNull(); // not stopped
    expect(await queued()).toHaveLength(1);
  });

  it('a finish of a run no longer in the view still goes to the run id (§3.6)', async () => {
    // A stopped run drops out of listRuns; its answers can still come from the form.
    const { deps, queued } = setup();
    const item = await tapRun(deps, 'R9', CTX, 'finish', { answers: { mood: 3 }, notes: 'ok' });
    expect(item?.payload).toMatchObject({
      run_id: 'r9',
      makes_entry: false,
      event: { type: 'finish', answers: { mood: 3 }, notes: 'ok' },
    });
    expect(await queued()).toHaveLength(1);
    // Other taps of an unknown run still do nothing.
    expect(await tapRun(deps, 'R9', CTX, 'stop')).toBeNull();
    expect(await queued()).toHaveLength(1);
  });

  it('a context for another version throws RunVersionMismatch', async () => {
    const { deps } = setup([serverRun('r1', [ev('r1', 'start', T0)])]);
    const err: unknown = await tapRun(deps, 'r1', { ...CTX, version: 2 }, 'lap').catch(
      (e: unknown) => e,
    );
    expect(err).toBeInstanceOf(RunVersionMismatch);
    expect(err).toMatchObject({ runId: 'r1', runVersion: 1 });
  });

  it('a stop makes the entry unless a required question is unanswered', async () => {
    const { deps, queued } = setup();
    const { runId } = await startRun(deps, CTX);
    await tapRun(deps, runId, CTX, 'stop');
    expect((await queued())[1]?.payload.makes_entry).toBe(true);

    const required = { ...CTX, requires_answers: true };
    const b = setup();
    const r = await startRun(b.deps, required);
    await tapRun(b.deps, r.runId, required, 'stop');
    const stop = (await b.queued())[1];
    expect(stop?.payload.makes_entry).toBe(false);
    // The run is finishing locally: the form's finish makes the entry.
    await tapRun(b.deps, r.runId, required, 'finish', { answers: { mood: 3 }, notes: 'n' });
    expect((await b.queued())[2]?.payload).toMatchObject({
      makes_entry: true,
      event: { type: 'finish', answers: { mood: 3 }, notes: 'n' },
    });
  });

  it('a discard of a run the server never saw leaves nothing queued (K6)', async () => {
    const { deps, queued } = setup();
    const { runId } = await startRun(deps, CTX);
    await tapRun(deps, runId, CTX, 'next');
    await tapRun(deps, runId, CTX, 'discard');
    expect(await queued()).toEqual([]);
  });
});

describe('review fixes', () => {
  it('stamps each tap when it was made, even behind a hanging send (H1)', async () => {
    let release: (r: Response) => void = () => undefined;
    const hanging = new Promise<Response>((r) => {
      release = r;
    });
    const { deps, outbox, clock, events } = setup([], { now: T0, offset: 0 }, () => hanging);
    const { runId } = await startRun(deps, CTX);
    const flushing = outbox.flush();
    clock.now = T0 + 1000;
    const lap1 = tapRun(deps, runId, CTX, 'next');
    clock.now = T0 + 2000;
    const lap2 = tapRun(deps, runId, CTX, 'lap');
    clock.now = T0 + 15_000;
    await Promise.all([lap1, lap2]);
    expect((await events()).map(atOf)).toEqual([T0, T0 + 1000, T0 + 2000]);
    release(new Response('{}', { status: 503 }));
    await flushing;
  });

  it('clamps after failed items of the run too (they may be retried)', async () => {
    const json = (status: number, body: unknown) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { 'Content-Type': 'application/json' },
      });
    const respond = (_: RequestInfo | URL, init?: RequestInit) => {
      const body = JSON.parse(init?.body as string) as { id: string; type: string };
      return Promise.resolve(
        body.type === 'pause'
          ? json(422, { code: 'invalid_request', detail: 'no', errors: [] })
          : json(200, runEventResult(body.id)),
      );
    };
    const { deps, outbox, queued } = setup([], { now: T0, offset: 0 }, respond);
    deps.acked = ackedItems; // the start, once acked
    const { runId } = await startRun(deps, CTX);
    await tapRun(deps, runId, CTX, 'pause');
    await outbox.flush();
    expect((await queued()).map((i) => [i.payload.event.type, i.status])).toEqual([
      ['pause', 'failed'],
    ]);
    // Same device time: after the start (T0) and the failed pause (T0 + 1).
    const lap = await tapRun(deps, runId, CTX, 'lap');
    expect(lap && atOf(lap.payload.event)).toBe(T0 + 2);
  });

  it("a finish of a stopped run doesn't make the entry; of a finishing one it does", async () => {
    const stopped = serverRun('r1', [ev('r1', 'start', T0), ev('s1', 'stop', T0 + 5000)], {
      status: 'stopped',
    });
    const a = setup([stopped]);
    const onStopped = await tapRun(a.deps, 'r1', CTX, 'finish', { answers: { mood: 1 } });
    expect(onStopped?.payload.makes_entry).toBe(false);
    const finishing = { ...stopped, status: 'finishing' as const };
    const b = setup([finishing]);
    const onFinishing = await tapRun(b.deps, 'r1', CTX, 'finish', { answers: { mood: 1 } });
    expect(onFinishing?.payload.makes_entry).toBe(true);
  });

  it('a finish carries its run’s aliases, so it waits for a stop queued under one (M2)', async () => {
    const finishing = serverRun('r9', [ev('r9', 'start', T0), ev('s9', 'stop', T0 + 5000)], {
      status: 'finishing',
      aliases: ['r1'],
    });
    const { deps } = setup([finishing]);
    const finish = await tapRun(deps, 'r9', CTX, 'finish', { answers: { mood: 1 } });
    expect(finish?.payload).toMatchObject({ run_id: 'r9', run_aliases: ['r1'] });
  });

  it('a stop with answers makes the entry even with a required question', async () => {
    const required = { ...CTX, requires_answers: true };
    const { deps } = setup();
    const { runId } = await startRun(deps, required);
    const stop = await tapRun(deps, runId, required, 'stop', { answers: { mood: 2 } });
    expect(stop?.payload).toMatchObject({ makes_entry: true, event: { answers: { mood: 2 } } });
  });

  it('refuses a context for another version than the run is pinned to (M2)', async () => {
    const { deps } = setup([serverRun('r1', [ev('r1', 'start', T0)])]);
    await expect(tapRun(deps, 'r1', { ...CTX, version: 2 }, 'lap')).rejects.toThrow(/version 1/);
  });

  it('looks once more after a listRuns fetch when the run is missing (M1)', async () => {
    const server: RunOut[] = [];
    const { deps } = setup(server);
    let fetched = 0;
    deps.refresh = () => {
      fetched += 1;
      server.push(serverRun('r1', [ev('r1', 'start', T0)]));
      return Promise.resolve();
    };
    const lap = await tapRun(deps, 'r1', CTX, 'lap');
    expect(fetched).toBe(1);
    expect(lap?.payload.event).toMatchObject({ type: 'lap', seg: 0 });
  });

  it('a run only the acked record knows is still there: no second start (M1)', async () => {
    const { deps, queued } = setup();
    const { runId } = await startRun(deps, CTX);
    const [start] = await queued();
    if (!start) throw new Error('no start');
    // Acked: gone from the queue, not in listRuns yet.
    await deps.outbox.discard(start.id);
    deps.acked = () => Promise.resolve([start]);
    expect(await startRun(deps, CTX)).toEqual({ runId, started: false });
  });
});

describe('a reminder’s Start (timers.md §10.2)', () => {
  /** A Start with nothing cached: the version's steps and questions are unknown. */
  const BLIND = { ...CTX, steps: null, requires_answers: null };

  it('a page Start after a reminder Start that knew no steps enqueues nothing', async () => {
    const { deps, queued } = setup();
    await startRun(deps, BLIND, { id: 'slot-1', reminder: true });
    expect(await startRun(deps, CTX)).toEqual({ runId: 'slot-1', started: false });
    expect((await queued()).map((i) => i.id)).toEqual(['slot-1']);
  });

  it('a run started with no steps can be stopped offline', async () => {
    const { deps, events } = setup();
    await startRun(deps, BLIND, { id: 'slot-1', reminder: true });
    expect(await tapRun(deps, 'slot-1', CTX, 'stop')).not.toBeNull();
    expect((await events()).map((e) => e.type)).toEqual(['start', 'stop']);
  });

  it('a pending stop closes the run: the next slot’s Start is a new run', async () => {
    const { deps, clock, queued } = setup();
    await startRun(deps, BLIND, { id: 'slot-1', reminder: true });
    clock.now += 60_000;
    await tapRun(deps, 'slot-1', CTX, 'stop'); // in the app, offline
    clock.now += 60_000;
    expect(await startRun(deps, BLIND, { id: 'slot-2', reminder: true })).toEqual({
      runId: 'slot-2',
      started: true,
    });
    expect(
      (await queued()).filter((i) => i.payload.event.type === 'start').map((i) => i.id),
    ).toEqual(['slot-1', 'slot-2']);
  });

  it('a pending discard closes it too', async () => {
    const { deps, outbox, clock } = setup();
    await startRun(deps, BLIND, { id: 'slot-1', reminder: true });
    await outbox.flush({ force: true }); // attempted (offline): K6 no longer drops it
    clock.now += 60_000;
    expect((await tapRun(deps, 'slot-1', CTX, 'discard'))?.payload.event.type).toBe('discard');
    expect((await startRun(deps, BLIND, { id: 'slot-2', reminder: true })).started).toBe(true);
  });

  it('a failed start doesn’t block a new Start, but is never replaced', async () => {
    const refuse = () =>
      Promise.resolve(
        new Response(JSON.stringify({ code: 'topic_archived', detail: 'archived', errors: [] }), {
          status: 409,
          headers: { 'Content-Type': 'application/json' },
        }),
      );
    const { deps, outbox, clock, queued } = setup([], { now: T0, offset: 0 }, refuse);
    await startRun(deps, BLIND, { id: 'slot-1', reminder: true });
    await outbox.flush({ force: true });
    const [failed] = await queued();
    expect(failed?.status).toBe('failed');
    clock.now += 60_000;
    expect((await startRun(deps, BLIND, { id: 'slot-1', reminder: true })).started).toBe(false);
    expect((await queued())[0]).toEqual(failed);
    expect((await startRun(deps, BLIND, { id: 'slot-2', reminder: true })).started).toBe(true);
  });
});

describe('reopen and remove (timers2.md §5.3, §5.5)', () => {
  const S = 1000;
  const start = ev('r1', 'start', T0);
  const next = ev('n1', 'next', T0 + 60 * S, { seg: 0 });
  const stop = ev('s1', 'stop', T0 + 90 * S);
  const view = async (deps: RunTapDeps) =>
    localRuns(deps.serverRuns(), await deps.outbox.list(), (await deps.acked?.()) ?? []);

  it('a reopen of a locally stopped run targets its terminal stop and opens it at once', async () => {
    const { deps, clock, queued } = setup();
    const { runId } = await startRun(deps, CTX);
    clock.now += 60 * S;
    const stopItem = await tapRun(deps, runId, CTX, 'stop');
    clock.now += 30 * S;
    const reopen = await tapRun(deps, runId, CTX, 'reopen');
    expect(reopen?.payload).toMatchObject({
      run_id: runId,
      makes_entry: false,
      event: { type: 'reopen', target: stopItem?.id },
    });
    expect(reopen?.payload.entry).toBeUndefined();
    expect(runById(await view(deps), runId)?.status).toBe('running');
    expect(await queued()).toHaveLength(3);
  });

  it("a reopen of a finishing server run targets the server's terminal", async () => {
    const finishing = serverRun('r1', [start, next, stop], { status: 'finishing' });
    const { deps } = setup([finishing]);
    const reopen = await tapRun(deps, 'r1', CTX, 'reopen');
    expect(reopen?.payload.event).toMatchObject({ type: 'reopen', target: 's1' });
  });

  it('a reopen of an open run, or of a discarded one, has no target: nothing is queued', async () => {
    const { deps, queued } = setup([serverRun('r1', [start, next])]);
    expect(await tapRun(deps, 'r1', CTX, 'reopen')).toBeNull();
    expect(await queued()).toEqual([]);
  });

  it("is refused while the topic has another locally open run (A15: the server's 409)", async () => {
    const finishing = serverRun('r1', [start, next, stop], { status: 'finishing' });
    const { deps, queued } = setup([finishing, serverRun('r2', [ev('r2', 'start', T0 + 100 * S)])]);
    expect(await tapRun(deps, 'r1', CTX, 'reopen')).toBeNull();
    const entry = entryOf('r0', [ev('r0', 'start', T0 - 600 * S), ev('s0', 'stop', T0 - 500 * S)]);
    expect(await tapRun(deps, 'r0', CTX, 'reopen', {}, { entry })).toBeNull();
    expect(await queued()).toEqual([]);
  });

  it('from an entry with no run row: the target is timing.terminal_id, and the entry rides along', async () => {
    const { deps, clock } = setup();
    clock.now = T0 + 120 * S;
    const entry = entryOf('r1', [start, next, stop]);
    const reopen = await tapRun(deps, 'r1', CTX, 'reopen', {}, { entry });
    expect(reopen?.payload).toMatchObject({
      run_id: 'r1',
      makes_entry: false,
      entry: entryPayload(entry),
      event: { type: 'reopen', target: 's1' },
    });
    expect(atOf(reopen?.payload.event ?? { at: '' })).toBe(T0 + 120 * S);
  });

  it('from a pre-v2 entry (no terminal_id): target null, which the server resolves (A12)', async () => {
    const { deps } = setup();
    const entry = entryOf('r1', [start, next, stop]);
    const preV2 = { ...entry, timing: { ...entry.timing, terminal_id: null } };
    const reopen = await tapRun(deps, 'r1', CTX, 'reopen', {}, { entry: preV2 });
    expect(reopen?.payload.event).toMatchObject({ type: 'reopen', target: null });
  });

  it('a reopen is stamped after the stop it reopens', async () => {
    const { deps, clock } = setup();
    clock.now = T0; // the device clock is behind the entry's stop
    const entry = entryOf('r1', [start, next, stop]);
    const reopen = await tapRun(deps, 'r1', CTX, 'reopen', {}, { entry });
    expect(atOf(reopen?.payload.event ?? { at: '' })).toBe(T0 + 90 * S + 1);
  });

  it('a remove takes the chosen event id: a pause or lap of the run', async () => {
    const run = serverRun(
      'r1',
      [start, ev('p1', 'pause', T0 + 10 * S), ev('u1', 'resume', T0 + 20 * S, { pause_id: 'p1' })],
      {},
    );
    const { deps } = setup([run]);
    const remove = await tapRun(deps, 'r1', CTX, 'remove', {}, { target: 'P1' });
    expect(remove?.payload.event).toMatchObject({ type: 'remove', target: 'p1' });
    // Not an event of the run, or not one a remove can name: nothing queued.
    expect(await tapRun(deps, 'r1', CTX, 'remove', {}, { target: 'zz' })).toBeNull();
    expect(await tapRun(deps, 'r1', CTX, 'remove', {}, { target: 'r1' })).toBeNull();
    expect(await tapRun(deps, 'r1', CTX, 'remove')).toBeNull();
  });

  it('a remove of a gap pause says whether it absorbed a user pause (P3-1)', async () => {
    // Vector reopen-while-paused-ends-pause, open again: the gap s1 took over pause p1.
    const absorbing = serverRun('r1', [
      start,
      ev('p1', 'pause', T0 + 30 * S),
      ev('s1', 'stop', T0 + 60 * S),
      ev('o1', 'reopen', T0 + 90 * S, { target: 's1' }),
    ]);
    const { deps } = setup([absorbing]);
    const gap = await tapRun(deps, 'r1', CTX, 'remove', {}, { target: 's1' });
    expect(gap?.payload.event).toMatchObject({ type: 'remove', target: 's1' });
    expect(gap?.payload.gap).toEqual({ absorbs: 'p1' });
    // A user pause's remove carries none.
    const user = await tapRun(deps, 'r1', CTX, 'remove', {}, { target: 'p1' });
    expect(user?.payload.gap).toBeUndefined();
    // A plain gap (nothing paused at the stop) absorbs nothing.
    const plain = serverRun('r1', [
      start,
      ev('s1', 'stop', T0 + 60 * S),
      ev('o1', 'reopen', T0 + 90 * S, { target: 's1' }),
    ]);
    const other = setup([plain]);
    const bare = await tapRun(other.deps, 'r1', CTX, 'remove', {}, { target: 's1' });
    expect(bare?.payload.gap).toEqual({ absorbs: null });
  });

  it("a remove from an entry names the timing's ids: a lap's event_id or a pause id", async () => {
    const { deps } = setup();
    const entry = entryOf(
      'r1',
      [
        start,
        ev('l1', 'lap', T0 + 10 * S, { seg: 0 }),
        ev('p1', 'pause', T0 + 20 * S),
        ev('u1', 'resume', T0 + 30 * S, { pause_id: 'p1' }),
        ev('s1', 'stop', T0 + 40 * S),
      ],
      { steps: [], laps: LAPS },
    );
    const lap = await tapRun(deps, 'r1', LAP_CTX, 'remove', {}, { target: 'l1', entry });
    expect(lap?.payload).toMatchObject({
      entry: entryPayload(entry),
      event: { type: 'remove', target: 'l1' },
    });
    const pause = await tapRun(deps, 'r1', LAP_CTX, 'remove', {}, { target: 'p1', entry });
    expect(pause?.payload.event).toMatchObject({ type: 'remove', target: 'p1' });
    expect(await tapRun(deps, 'r1', LAP_CTX, 'remove', {}, { target: 'zz', entry })).toBeNull();
  });

  it('carries the version’s lap types, so the local view labels laps (overlay included)', async () => {
    const { deps } = setup();
    const { runId } = await startRun(deps, LAP_CTX);
    const lap = await tapRun(deps, runId, LAP_CTX, 'lap');
    expect(lap?.payload.laps).toEqual(LAPS);
  });

  describe('makesEntry for a re-stop', () => {
    it('a re-stop of a reopened run that has its entry makes none (the entry exists)', async () => {
      const { deps, clock, queued } = setup();
      const { runId } = await startRun(deps, CTX);
      clock.now += 60 * S;
      await tapRun(deps, runId, CTX, 'stop');
      clock.now += 30 * S;
      await tapRun(deps, runId, CTX, 'reopen');
      clock.now += 30 * S;
      const restop = await tapRun(deps, runId, CTX, 'stop');
      expect(restop?.payload.makes_entry).toBe(false);
      // The first stop makes it: the optimistic entry is projected once, from the re-stop.
      expect((await queued()).map((i) => i.payload.makes_entry)).toEqual([
        false,
        true,
        false,
        false,
      ]);
    });

    it('nor of a server run reopened from its entry', async () => {
      const reopened = serverRun('r1', [
        start,
        next,
        stop,
        ev('o1', 'reopen', T0 + 120 * S, { target: 's1' }),
      ]);
      const { deps } = setup([reopened]);
      const restop = await tapRun(deps, 'r1', CTX, 'stop');
      expect(restop?.payload.makes_entry).toBe(false);
    });

    it('a reopened finishing run (no entry): a re-stop follows the v1 rule', async () => {
      const required = { ...CTX, requires_answers: true };
      const reopened = serverRun('r1', [
        start,
        next,
        stop,
        ev('o1', 'reopen', T0 + 120 * S, { target: 's1' }),
      ]);
      const a = setup([reopened]);
      expect((await tapRun(a.deps, 'r1', required, 'stop'))?.payload.makes_entry).toBe(false);
      const b = setup([reopened]);
      const answered = await tapRun(b.deps, 'r1', required, 'stop', { answers: { mood: 2 } });
      expect(answered?.payload.makes_entry).toBe(true);
    });
  });
});

// lap-move.md §2.3: a backdated tap is stamped at the chosen instant (no clamp), with `seg` the
// open segment's index in the local view; the no-change check guards it, and a refusal
// queues nothing.
describe('tapRun with `at` (a backdated tap)', () => {
  const S = 1000;
  /** Started at T0, lapped at T0 + 60 s (Lap 2, seg 1, open); the device is at T0 + 120 s. */
  const lapped = () =>
    serverRun('r1', [ev('r1', 'start', T0), ev('l1', 'lap', T0 + 60 * S, { seg: 0 })]);

  it('is stamped at `at` exactly, with seg = open.index', async () => {
    const { deps, queued } = setup([lapped()], { now: T0 + 120 * S, offset: 0 });
    const item = await tapRun(deps, 'r1', CTX, 'lap', {}, { at: T0 + 90 * S });
    expect(item?.payload.event).toEqual({ type: 'lap', at: '2026-10-24T08:01:30Z', seg: 1 });
    expect((await queued()).map((i) => i.id)).toEqual([item?.id]);
  });

  it('a pause carries no seg', async () => {
    const { deps } = setup([lapped()], { now: T0 + 120 * S, offset: 0 });
    const item = await tapRun(deps, 'r1', CTX, 'pause', {}, { at: T0 + 100 * S });
    expect(item?.payload.event).toEqual({ type: 'pause', at: '2026-10-24T08:01:40Z' });
  });

  it('at or below the floor: rejects with the reason, and nothing is queued', async () => {
    const { deps, queued } = setup([lapped()], { now: T0 + 120 * S, offset: 0 });
    const refused = tapRun(deps, 'r1', CTX, 'lap', {}, { at: T0 + 60 * S });
    await expect(refused).rejects.toBeInstanceOf(BackdateRefused);
    await expect(refused).rejects.toMatchObject({ check: { failure: 'range' } });
    // After now (the stamp a plain tap would get): also refused.
    await expect(tapRun(deps, 'r1', CTX, 'lap', {}, { at: T0 + 121 * S })).rejects.toMatchObject({
      check: { failure: 'range' },
    });
    // A kind that can't be backdated.
    await expect(tapRun(deps, 'r1', CTX, 'stop', {}, { at: T0 + 90 * S })).rejects.toMatchObject({
      check: { failure: 'not_offered' },
    });
    expect(await queued()).toEqual([]);
  });

  it('checks against the local view: a queued lap of this device moves the floor', async () => {
    const { deps, queued } = setup([lapped()], { now: T0 + 120 * S, offset: 0 });
    await tapRun(deps, 'r1', CTX, 'lap'); // a plain lap at T0 + 120 s, queued
    const run = runById(localRuns(deps.serverRuns(), await deps.outbox.list()), 'r1');
    if (!run) throw new Error('no run');
    expect(backdateWindow(run, CTX, 'lap', T0 + 130 * S)?.range).toEqual({
      lo: T0 + 120 * S + 1,
      hi: T0 + 130 * S,
    });
    await expect(tapRun(deps, 'r1', CTX, 'lap', {}, { at: T0 + 90 * S })).rejects.toBeInstanceOf(
      BackdateRefused,
    );
    expect(await queued()).toHaveLength(1);
  });

  it('the seven-day cap: a one-instant range before now is offered, an empty one is not', async () => {
    const WEEK = 7 * 24 * 60 * 60 * S;
    const { deps } = setup([serverRun('r1', [ev('r1', 'start', T0)])], {
      now: T0 + WEEK + 60 * S,
      offset: 0,
    });
    await tapRun(deps, 'r1', LAP_CTX, 'lap', {}, { at: T0 + WEEK - 1 });
    let run = runById(localRuns(deps.serverRuns(), await deps.outbox.list()), 'r1');
    if (!run) throw new Error('no run');
    expect(backdateWindow(run, LAP_CTX, 'lap', T0 + WEEK + 60 * S)?.range).toEqual({
      lo: T0 + WEEK,
      hi: T0 + WEEK,
    });
    await tapRun(deps, 'r1', LAP_CTX, 'lap', {}, { at: T0 + WEEK });
    run = runById(localRuns(deps.serverRuns(), await deps.outbox.list()), 'r1');
    if (!run) throw new Error('no run');
    expect(backdateWindow(run, LAP_CTX, 'lap', T0 + WEEK + 60 * S)?.range).toBeNull();
  });

  it('a backdated lap hands its new segment’s past alerts to `recordFired` first', async () => {
    const alerts = [
      { key: 'half', label: 'Half way', at: '30s', at_ms: 30 * S },
      { key: 'done', label: 'Done', at: '90s', at_ms: 90 * S },
    ];
    const ctx: RunContext = {
      ...LAP_CTX,
      laps: [
        { key: 'run', label: 'Run' },
        { key: 'rest', label: 'Rest', alerts },
      ],
    };
    const { deps } = setup([serverRun('r1', [ev('r1', 'start', T0)])], {
      now: T0 + 120 * S,
      offset: 0,
    });
    let seen: string[] | null = null;
    const recordFired = (fired: PlannedAlert[]) => {
      seen = fired.map((a) => `${a.key}@${String(a.seg_started_at)}`);
    };
    // Rest 1 opens at T0 + 80 s: Half way (T0 + 110 s) is past at T0 + 120 s, Done isn't.
    const item = await tapRun(deps, 'r1', ctx, 'lap', {}, { at: T0 + 80 * S, recordFired });
    expect(item?.payload.event.seg).toBe(0);
    expect(seen).toEqual([`half@${String(T0 + 80 * S)}`]);
    // Refused taps record nothing.
    seen = null;
    await expect(
      tapRun(deps, 'r1', ctx, 'lap', {}, { at: T0 + 10 * S, recordFired }),
    ).rejects.toBeInstanceOf(BackdateRefused);
    expect(seen).toBeNull();
  });
});
