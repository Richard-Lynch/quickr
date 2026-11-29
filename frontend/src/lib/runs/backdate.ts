/**
 * Backdated taps: the floor and the no-change check (docs/specs/lap-move.md §2.2).
 *
 * A backdated tap is an ordinary `lap`, `next` or `pause` whose `at` the user chose, earlier
 * than now ("Lap earlier…"). The fold already orders taps by `at`, so nothing on the wire
 * changes; this module decides *which* earlier instants are safe. A port of
 * backend/app/services/run_backdate.py, the reference; `shared/fixtures/
 * run-backdate-vectors.json` is the contract (`backdate.vectors.test.ts`). iOS: QuickrCore
 * `RunBackdate`.
 *
 * - {@link checkBackdate} is the normative guard: folding the local view with the candidate
 *   leaves every known event with its effect, and every segment and pause with its owner.
 * - {@link backdateFloor} and {@link backdateRange} are the conservative bound the sheet
 *   shows before a time is picked. Every instant in the range passes the check.
 *
 * Every instant is an integer count of epoch milliseconds, as in `fold.ts`.
 */
import { fold, MAX_RUN_MS } from './fold';
import type { Effect, FoldTimer, RunEvent, RunState, Segment } from './types';

export type BackdateKind = 'lap' | 'next' | 'pause';
export type CheckFailure =
  'not_offered' | 'range' | 'not_applied' | 'effect_changed' | 'segment_owner' | 'pause_owner';

/** The outcome of {@link checkBackdate}: `failure` null when the tap is allowed. */
export interface BackdateCheck {
  failure: CheckFailure | null;
  /** The event whose effect changed (`effect_changed` only). */
  event_id: string | null;
}

export const BACKDATE_KINDS: readonly BackdateKind[] = ['lap', 'next', 'pause'];

const OK: BackdateCheck = Object.freeze({ failure: null, event_id: null });
const fail = (failure: CheckFailure, eventId: string | null = null): BackdateCheck => ({
  failure,
  event_id: eventId,
});

/**
 * Void reasons that depend on the open segment (lap floor) or the open pause (pause floor) at
 * the event's instant: a new boundary before such an event can change its reason.
 */
const SEG_VOID: ReadonlySet<string> = new Set(['stale', 'no_step']);
const PAUSE_VOID: ReadonlySet<string> = new Set(['already_paused', 'not_paused', 'stale']);

const lc = (id: string): string => id.toLowerCase();

/**
 * §2.1: Lap at… while Lap is the primary action, Next at… while Next is, Pause at… while
 * running.
 */
export function offered(kind: BackdateKind, state: RunState): boolean {
  if ((state.status !== 'running' && state.status !== 'paused') || state.open === null)
    return false;
  switch (kind) {
    case 'lap':
      return state.open.kind === 'lap' || state.next_step === null;
    case 'next':
      return state.open.kind === 'step' && state.next_step !== null;
    case 'pause':
      return state.status === 'running';
  }
}

function constrains(
  kind: BackdateKind,
  e: RunEvent,
  effect: Effect,
  byId: ReadonlyMap<string, RunEvent>,
): boolean {
  const applied = effect.effect === 'applied';
  const reason = effect.reason ?? '';
  if (kind === 'lap' || kind === 'next') {
    if (applied) {
      if (e.type === 'next' || e.type === 'lap' || e.type === 'skip' || e.type === 'reopen')
        return true;
      if (e.type === 'remove') {
        // A removed lap's ghost window ends at the remove.
        return byId.get(lc(e.target ?? ''))?.type === 'lap';
      }
      return false;
    }
    return (e.type === 'next' || e.type === 'lap' || e.type === 'skip') && SEG_VOID.has(reason);
  }
  if (applied) return e.type === 'pause' || e.type === 'resume' || e.type === 'reopen';
  return (e.type === 'pause' || e.type === 'resume') && PAUSE_VOID.has(reason);
}

/**
 * §2.2: the latest instant a tap of `kind` at an earlier instant could change the meaning
 * of. `state` is the fold of `events`; `alertFloor` (pause only) is the latest instant at or
 * before now of the open segment's alerts (`alertFloor` in `alerts.ts`).
 */
export function backdateFloor(
  kind: BackdateKind,
  state: RunState,
  events: readonly RunEvent[],
  alertFloor: number | null = null,
): number {
  // As the reference's dict: a repeated id keeps its last occurrence.
  const byId = new Map(events.map((e) => [lc(e.id), e] as const));
  let floor = state.started_at;
  for (const [eid, effect] of Object.entries(state.effects)) {
    const e = byId.get(eid);
    if (e !== undefined && constrains(kind, e, effect, byId)) floor = Math.max(floor, e.at);
  }
  if (kind === 'pause' && alertFloor !== null) floor = Math.max(floor, alertFloor);
  return floor;
}

/** An inclusive `[lo, hi]` range of instants (epoch ms). */
export interface BackdateRange {
  lo: number;
  hi: number;
}

/**
 * §2.2: `[floor + 1 ms, min(now, start + 7 days)]`, both inclusive, or null when it is empty
 * or the kind isn't offered. `now` is the stamp a plain tap would get.
 */
export function backdateRange(
  kind: BackdateKind,
  state: RunState,
  events: readonly RunEvent[],
  now: number,
  alertFloor: number | null = null,
): BackdateRange | null {
  if (!offered(kind, state)) return null;
  const lo = backdateFloor(kind, state, events, alertFloor) + 1;
  const hi = Math.min(now, state.started_at + MAX_RUN_MS);
  return lo <= hi ? { lo, hi } : null;
}

/** The tap a backdated `kind` at `at` sends: `seg` is the open segment's index (§2.3). */
export function candidate(
  kind: BackdateKind,
  eventId: string,
  at: number,
  state: RunState,
): RunEvent {
  const seg = kind === 'pause' || state.open === null ? null : state.open.index;
  return { id: eventId, type: kind, at, seg, step: null, pause_id: null, target: null };
}

export interface CheckOptions {
  alertFloor?: number | null;
  /** False skips condition 2 (the range): what an instant at or below the floor would change. */
  bounded?: boolean;
}

/**
 * §2.2's no-change check of `tap` (a `lap`, `next` or `pause`) against the local view
 * `events` (in arrival order) of run `runId` over `timer`. Conditions 1 to 6, in order; the
 * first that fails is the result.
 */
export function checkBackdate(
  runId: string,
  timer: FoldTimer,
  events: readonly RunEvent[],
  tap: RunEvent,
  now: number,
  { alertFloor = null, bounded = true }: CheckOptions = {},
): BackdateCheck {
  const kind = tap.type as BackdateKind;
  if (!BACKDATE_KINDS.includes(kind)) throw new Error(`not a backdatable kind: ${tap.type}`);
  const before = fold(runId, timer, events);
  if (!offered(kind, before)) return fail('not_offered');
  if (bounded) {
    const range = backdateRange(kind, before, events, now, alertFloor);
    if (range === null || tap.at < range.lo || tap.at > range.hi) return fail('range');
  }
  const after = fold(runId, timer, [...events, tap]);
  const own = after.effects[lc(tap.id)];
  if (own?.effect !== 'applied') return fail('not_applied');
  for (const [eid, was] of Object.entries(before.effects)) {
    const now_ = after.effects[eid];
    if (now_?.effect !== was.effect || now_.reason !== was.reason)
      return fail('effect_changed', eid);
  }
  if (!segmentsKept(kind, before, after, tap)) return fail('segment_owner');
  if (!samePauses(before, after)) return fail('pause_owner');
  if (after.paused_since !== (kind === 'pause' ? tap.at : before.paused_since))
    return fail('pause_owner');
  return OK;
}

/** A closed segment's identity and boundaries, not its paused time (a pause changes that). */
const boundsKey = (s: Segment): string =>
  JSON.stringify([s.event_id, s.opened_by, s.started_at, s.ended_at]);

/** §2.2 condition 5. */
function segmentsKept(
  kind: BackdateKind,
  before: RunState,
  after: RunState,
  tap: RunEvent,
): boolean {
  if (before.open === null || after.open === null) return false;
  const old = before.segments.map(boundsKey);
  const neu = after.segments.map(boundsKey);
  if (kind === 'pause') {
    return (
      neu.length === old.length &&
      neu.every((k, i) => k === old[i]) &&
      after.open.index === before.open.index &&
      after.open.started_at === before.open.started_at
    );
  }
  if (neu.length !== old.length + 1 || !old.every((k, i) => k === neu[i])) return false;
  const split = after.segments.at(-1);
  return (
    split?.started_at === before.open.started_at &&
    split.ended_at === tap.at &&
    after.open.index === before.open.index + 1 &&
    after.open.started_at === tap.at
  );
}

/** §2.2 condition 6's first half: the closed pauses, with their ids. */
function samePauses(before: RunState, after: RunState): boolean {
  return (
    before.pauses.length === after.pauses.length &&
    before.pauses.every((p, i) => {
      const q = after.pauses[i];
      return q?.start === p.start && q.end === p.end && q.id === p.id;
    })
  );
}
