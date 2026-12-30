/**
 * The run fold: a run's events in, its state and timing out (timers.md §4, §2.3, as changed
 * by timers2.md §3: fold v4, lap-move.md §3.3: fold v5, `move`, and run-epic.md §1: fold v6,
 * a lap that names its type, `mark`, `exclude`, moves of the start, the stop and a mark, the
 * automatic stop and the `reopen` with `gap: "active"`).
 *
 * A port of backend/app/services/run_fold.py, the reference. `shared/fixtures/
 * run-fold-vectors.json` is the contract the server, the PWA and the iOS app all check.
 * Every instant is an integer count of epoch milliseconds (`instant.ts`), so durations
 * are exact integer differences and segment sums equal the totals exactly. No `Date`.
 *
 * - {@link fold} replays a run's events (in arrival order) over its version's timer (steps
 *   and lap types) into a {@link RunState}. Pass 1, by arrival: terminals, reopens (and
 *   their revert by a discard) and removes. Pass 2, by `(at, rank, id)`: every other tap,
 *   with each reopened stop as a gap pause and each reopen as a gap resume (timers2.md
 *   §3.4); a resume at the same instant as the pause it names comes right after it. Pass 3,
 *   by arrival: moves, against the folded boundaries and pause edges (lap-move.md §3.3).
 *   Effects are outputs of one fold only: nothing is retained between folds.
 * - {@link moveTargets} gives each movable boundary and pause edge with its window, for the
 *   adjust-time sheet (lap-move.md §3.5).
 * - {@link projectTiming} turns a stopped run's state into the entry's {@link Timing}.
 *
 * Decided outside the fold, by the server (§3.6, §3.7, §4.4; timers2.md §3.6): `finish`
 * (no effect here), the discard of a finishing run, `finishing` versus `stopped` (the fold
 * says `stopped`), and the `frozen` cut-off after which arrivals are void and not folded.
 */
import { formatInstant, parseInstant } from './instant';
import type {
  Effect,
  FoldStatus,
  FoldTimer,
  Frozen,
  LapType,
  Mark as RunMark,
  MarkWire,
  OpenSegment,
  OpenedBy,
  Pause,
  PauseWire,
  RunEvent,
  RunEventWire,
  RunState,
  RunStateWire,
  RunStatus,
  Segment,
  SegmentWire,
  StoredPauseWire,
  StoredSegmentWire,
  StoredTimingWire,
  Timing,
  TimingWire,
  TimerStep,
  VoidReason,
} from './types';
import { MOVE_TARGET_TYPES, RUN_EVENT_TYPES } from './types';

/** §5: a run lasts at most 7 days from its start. */
export const MAX_RUN_MS = 7 * 24 * 60 * 60 * 1000;
/** run-epic.md §1.5: a moved start, at most this before the original. */
export const START_MOVE_BACK_MS = 24 * 60 * 60 * 1000;

const APPLIED: Effect = Object.freeze({ effect: 'applied', reason: null });
const effectOf = (reason: VoidReason | null): Effect =>
  reason === null ? APPLIED : { effect: 'void', reason };

const lc = (id: string): string => id.toLowerCase();

/**
 * The lap type key and label of the run's `n`-th lap segment (1-based): laps cycle through
 * the lap types in order with a per-type ordinal ("Run 1, Rest 1, Run 2"); with no lap
 * types, `[null, "Lap n"]` (timers2.md §3.2).
 */
export function lapTyping(
  n: number,
  laps: readonly LapType[] = [],
): [lapType: string | null, label: string] {
  const count = laps.length;
  const type = count ? laps[(n - 1) % count] : undefined;
  if (type === undefined) return [null, `Lap ${n}`];
  return [type.key, `${type.label} ${Math.floor((n - 1) / count) + 1}`];
}

/** The label of the run's `n`-th lap segment (1-based). */
export function lapLabel(n: number, laps: readonly LapType[] = []): string {
  return lapTyping(n, laps)[1];
}

/**
 * The lap segments' types and labels, walked in time order (run-epic.md §1.2): a lap whose
 * opener names one of the timer's lap types has it (an unknown key reads as none named); else
 * it takes the type after the previous lap's, wrapping, and the first lap the first type. The
 * label is the type's label and how many laps of that type there are so far. With no lap types
 * every lap has no type and reads "Lap n".
 */
export class LapWalk {
  private readonly laps: readonly LapType[];
  private readonly index = new Map<string, number>();
  private readonly counts: number[];
  private previous: number | null = null;
  private n = 0;

  constructor(laps: readonly LapType[] = []) {
    this.laps = laps;
    laps.forEach((t, i) => {
      if (!this.index.has(t.key)) this.index.set(t.key, i);
    });
    this.counts = laps.map(() => 0);
  }

  /** The index of the type the next lap takes; null with no lap types. */
  private peek(named: string | null = null): number | null {
    if (this.laps.length === 0) return null;
    const i = named === null ? undefined : this.index.get(named);
    if (i !== undefined) return i;
    return this.previous === null ? 0 : (this.previous + 1) % this.laps.length;
  }

  take(named: string | null = null): [lapType: string | null, label: string] {
    this.n += 1;
    const i = this.peek(named);
    const type = i === null ? undefined : this.laps[i];
    if (i === null || type === undefined) return [null, `Lap ${this.n}`];
    this.previous = i;
    const count = (this.counts[i] ?? 0) + 1;
    this.counts[i] = count;
    return [type.key, `${type.label} ${count}`];
  }

  /** The type an unnamed lap would take now; null with no lap types. */
  nextKey(): string | null {
    const i = this.peek();
    return i === null ? null : (this.laps[i]?.key ?? null);
  }
}

/**
 * A walk that has taken every lap of `segments` (closed, then the open one if given) at the
 * type it has: where the fold's walk stands after them. For the projections that extend a
 * folded state or timing without its events (`localView.ts`): the next `take()` is the lap an
 * unnamed `lap` tap opens, `nextKey()` the type after it.
 */
export function lapWalkOver(
  segments: readonly Pick<Segment, 'kind' | 'lap_type'>[],
  laps: readonly LapType[] = [],
): LapWalk {
  const walk = new LapWalk(laps);
  for (const s of segments) if (s.kind === 'lap') walk.take(s.lap_type);
  return walk;
}

/**
 * Whether every lap of `segments` has the type plain rotation gives it (no lap names a type
 * out of turn): then the ordinal rule of fold v5 and the walk of fold v6 agree.
 */
export function lapsRotate(
  segments: readonly Pick<Segment, 'kind' | 'lap_type'>[],
  laps: readonly LapType[] = [],
): boolean {
  let n = 0;
  return segments.every((s) => s.kind !== 'lap' || s.lap_type === lapTyping((n += 1), laps)[0]);
}

/**
 * Replay `events` (in arrival order) of run `runId` over its version's `timer` (its steps
 * and lap types; variables and alerts are not fold inputs, timers2.md §3.1).
 *
 * The run's own start (the event whose id is `runId`) must be among them. A stop before
 * the start or more than 7 days after it is void (`before_start`, `too_long`) and doesn't
 * close the run.
 */
export function fold(
  runId: string,
  timer: FoldTimer,
  events: readonly RunEvent[],
  frozen: Frozen | null = null,
): RunState {
  return foldRun(runId, timer, events, frozen).state;
}

/** One fold: its state, and pass 3's final instants (for {@link moveTargets}). */
function foldRun(
  runId: string,
  timer: FoldTimer,
  events: readonly RunEvent[],
  frozen: Frozen | null,
): { state: RunState; retime: Retime } {
  const id = lc(runId);
  const start = events.find((e) => lc(e.id) === id && e.type === 'start');
  if (!start) throw new Error("the run's start event is missing");
  const effects: Record<string, Effect> = {};
  const arrival = new Arrival(id, start, effects);
  arrival.pass(events, frozen);
  const terminal = arrival.terminal;

  const clock = new Clock(timer, start.at, arrival.removed);
  const end = terminal ? terminal.at : null;
  const items: (RunEvent | Role)[] = [...arrival.accepted, ...arrival.gaps()];
  for (const item of items.sort(timeOrder(arrival.accepted))) {
    if (isRole(item)) {
      // Never recorded; skipped outside the run.
      if (item.at >= start.at && (end === null || item.at <= end)) clock.role(item);
      continue;
    }
    let reason: VoidReason | null;
    if (item.at < start.at) reason = 'before_start';
    else if (end !== null && item.at > end) reason = 'after_stop';
    else if (item.at > start.at + MAX_RUN_MS) reason = 'too_long';
    else reason = clock.apply(item);
    effects[lc(item.id)] = effectOf(reason);
  }
  const stop = terminal !== null && terminal.type === 'stop' ? terminal : null;
  const stopEndedPause = stop !== null && clock.isPaused;
  if (stop !== null) clock.endPause(stop.at); // stop while paused ends the pause (not movable)
  const walls = arrival
    .wallPairs()
    .filter(([s]) => s.at >= start.at && (end === null || s.at <= end))
    .map(([s, r]): Wall => [s.at, r.at]);
  // Pass 3 (lap-move.md §3.3, run-epic.md §1.5): the start and the stop may move too.
  const retime = clock.retime(start.at, arrival, walls, stop, stopEndedPause, effects);
  const startedAt = retime.b0;
  const stoppedAt = stop === null ? null : retime.bEnd;
  const marks = judgeMarks(arrival, retime.markAt, startedAt, stoppedAt, effects);
  const state = clock.state(id, startedAt, stoppedAt, terminal, arrival, marks, effects);
  const reopenId = arrival.openReopenId;
  return {
    state:
      reopenId !== null && (state.status === 'running' || state.status === 'paused')
        ? { ...state, reopen_id: reopenId }
        : state,
    retime,
  };
}

/**
 * After pass 3 (run-epic.md §1.3): each mark in arrival order against the run's final start and
 * end and its own instant after any move. The applied ones, by instant then id. A `kind` this
 * client doesn't know is kept as it is: every reader treats it as a plain mark.
 */
function judgeMarks(
  arrival: Arrival,
  markAt: ReadonlyMap<string, number>,
  startedAt: number,
  stoppedAt: number | null,
  effects: Record<string, Effect>,
): RunMark[] {
  const out: RunMark[] = [];
  for (const e of arrival.marks) {
    const eid = lc(e.id);
    const at = markAt.get(eid) ?? e.at;
    let reason: VoidReason | null = null;
    if (arrival.removed.has(eid)) reason = 'deleted';
    else if (at < startedAt) reason = 'before_start';
    else if (stoppedAt !== null && at > stoppedAt) reason = 'after_stop';
    else if (at > startedAt + MAX_RUN_MS) reason = 'too_long';
    else out.push({ id: eid, at, label: e.label ?? null, kind: e.kind || 'mark' });
    effects[eid] = effectOf(reason);
  }
  return out.sort((a, b) => a.at - b.at || cmp(a.id, b.id));
}

/**
 * A boundary or pause edge a `move` can name now, with the window its `to` must land in
 * (lap-move.md §3.3, pass 3's `window`, at the instants every earlier move left).
 *
 * - `boundary`: the opener of segment `index` (1-based: `segments[index]`, or the open
 *   segment when `index` is the closed count). Segment 0's start (the run's start) isn't one.
 * - `pause_start` / `pause_end`: an edge of pause `index` in time order (`state.pauses`,
 *   then the open pause as `pauses.length`). Only an edge a user `pause`/`resume` made is
 *   movable: a gap's edges, a stop's end of a pause and a takeover pause's end aren't listed.
 *
 * `lo` and `hi` are exclusive (`lo < to < hi`), with `hi` capped at `now + 1`: a move's `to`
 * can't be later than its own `at` (the stamp a plain tap would get now). `min` and `max` are
 * the same bounds inclusive, in whole milliseconds; `min > max` when nothing can be picked.
 */
export interface MoveTarget {
  /** The event id a move names (lowercase): the opener, the user pause or the user resume. */
  target: string;
  kind: 'boundary' | 'pause_start' | 'pause_end';
  index: number;
  /** Its instant now. */
  at: number;
  lo: number;
  hi: number;
  min: number;
  max: number;
}

/** The fold's events of `id`'s run with no steps: windows don't depend on the timer. */
const NO_TIMER: FoldTimer = { steps: [], laps: [] };

/**
 * Every boundary and pause edge of the run that a `move` stamped `now` can name, with its
 * window (see {@link MoveTarget}), from `events` in arrival order (the server's, then any
 * queued ones). Pass 3's instants don't depend on the timer's steps or lap types, so it is
 * optional (an entry's run whose version isn't known here). Throws as {@link fold} does
 * (no start).
 */
export function moveTargets(
  runId: string,
  events: readonly RunEvent[],
  now: number,
  timer: FoldTimer = NO_TIMER,
  frozen: Frozen | null = null,
): MoveTarget[] {
  const { retime } = foldRun(runId, timer, events, frozen);
  const kinds = { b: 'boundary', start: 'pause_start', end: 'pause_end' } as const;
  const out: MoveTarget[] = [];
  for (const [target, mark] of retime.movable) {
    const [lo, windowHi] = retime.window(mark);
    const hi = Math.min(windowHi, now + 1);
    out.push({
      target,
      kind: kinds[mark[0]],
      index: mark[0] === 'b' ? mark[1] + 1 : mark[1],
      at: retime.instant(mark),
      lo,
      hi,
      min: lo + 1,
      max: hi - 1,
    });
  }
  return out.sort((x, y) => x.at - y.at || x.target.localeCompare(y.target));
}

/** The {@link MoveTarget} for event `target` (any case), or null when it can't be moved. */
export function moveTargetOf(targets: readonly MoveTarget[], target: string): MoveTarget | null {
  const id = lc(target);
  return targets.find((t) => t.target === id) ?? null;
}

/**
 * The applied reopen that cleared the current terminal of an open run, from its events in
 * arrival order and their effects (what `fold` sets as `RunState.reopen_id`): the last
 * applied reopen with no applied stop or discard after it. For a state that didn't come from
 * `fold` (the server's). iOS: `RunFold.openReopen(events:effects:status:)`.
 */
export function openReopen(
  events: readonly RunEvent[],
  effects: Readonly<Record<string, Effect>>,
  status: RunStatus,
): string | null {
  if (status !== 'running' && status !== 'paused') return null;
  let open: string | null = null;
  const seen = new Set<string>();
  for (const e of events) {
    const id = lc(e.id);
    if (seen.has(id)) continue;
    seen.add(id);
    if (effects[id]?.effect !== 'applied') continue;
    if (e.type === 'reopen') open = id;
    else if (e.type === 'stop' || e.type === 'discard') open = null;
  }
  return open;
}

/**
 * The event that opened the open segment `open` (lowercase id; null for segment 0, the run's
 * start), from the run's events in arrival order and their effects (what `fold` sets as
 * `RunState.open_event_id`): the `open.index`-th applied next or lap in pass 2's order
 * (`at`, then id). Moves don't reorder boundaries, so the original instants order them. For a
 * state that didn't come from `fold` (the server's).
 */
export function openOpener(
  events: readonly RunEvent[],
  effects: Readonly<Record<string, Effect>>,
  open: Pick<OpenSegment, 'index'> | null,
): string | null {
  if (open === null || open.index === 0) return null;
  const seen = new Set<string>();
  const openers: RunEvent[] = [];
  for (const e of events) {
    const id = lc(e.id);
    if (seen.has(id)) continue;
    seen.add(id);
    if ((e.type === 'next' || e.type === 'lap') && effects[id]?.effect === 'applied')
      openers.push(e);
  }
  openers.sort((a, b) => a.at - b.at || cmp(lc(a.id), lc(b.id)));
  const opener = openers[open.index - 1];
  return opener === undefined ? null : lc(opener.id);
}

/**
 * A reopened stop's gap pause (id = the stop's) or a reopen's gap resume (id = the
 * reopen's) in pass 2 (timers2.md §3.4). Ids are lowercase.
 */
export interface Role {
  role: 'gap_pause' | 'gap_resume';
  at: number;
  id: string;
}

const isRole = (x: RunEvent | Role): x is Role => 'role' in x;

type SortKey = [number, number, string, number, string];

const cmp = <T extends number | string>(x: T, y: T): number => (x < y ? -1 : x > y ? 1 : 0);

const compareKeys = (a: SortKey, b: SortKey): number =>
  cmp(a[0], b[0]) || cmp(a[1], b[1]) || cmp(a[2], b[2]) || cmp(a[3], b[3]) || cmp(a[4], b[4]);

/**
 * Pass 2's order `(at, rank, id)` ascending, ids lowercase: at equal `at` a gap pause
 * (rank 0) comes before every user event (rank 1) and a gap resume (rank 2) after them;
 * among user events a resume at the same instant as the pause it names comes right after
 * that pause (several such resumes by id).
 */
export function timeOrder(
  accepted: readonly RunEvent[],
): (a: RunEvent | Role, b: RunEvent | Role) => number {
  const pauses = new Map<string, number>();
  for (const e of accepted) if (e.type === 'pause') pauses.set(lc(e.id), e.at);
  const key = (x: RunEvent | Role): SortKey => {
    if (isRole(x)) return [x.at, x.role === 'gap_pause' ? 0 : 2, x.id, 0, ''];
    const named = lc(x.pause_id ?? '');
    if (x.type === 'resume' && pauses.get(named) === x.at) return [x.at, 1, named, 1, lc(x.id)];
    return [x.at, 1, lc(x.id), 0, ''];
  };
  return (a, b) => compareKeys(key(a), key(b));
}

/** An applied (stop, reopen) pair: the stop's gap pause and the reopen's gap resume. */
type RolePair = readonly [stop: RunEvent, reopen: RunEvent];

/**
 * Pass 1, arrival order (§4.2, timers2.md §3.4): duplicates, starts, the frozen cut-off,
 * terminals, reopens (and their revert by a discard) and removes. Records their effects;
 * leaves the terminal, the events for pass 2, the role pairs and the removed targets.
 */
class Arrival {
  /** The first occurrence of each (lowercase) id. */
  private readonly seen = new Map<string, RunEvent>();
  terminal: RunEvent | null = null;
  readonly accepted: RunEvent[] = [];
  /** The pair whose reopen cleared the CURRENT terminal. */
  private openReopen: RolePair | null = null;
  private readonly roles: RolePair[] = [];
  /** Reopened with gap "active" (run-epic.md §1.6): no gap pause, no wall. */
  private readonly active: RolePair[] = [];
  /** Marks in arrival order, judged after pass 3 (run-epic.md §1.3). */
  readonly marks: RunEvent[] = [];
  /** Excludes whose target was seen first, in arrival order (run-epic.md §1.4). */
  readonly excludes: RunEvent[] = [];
  /** Target id (lowercase) → the remove that applied. */
  readonly removed = new Map<string, RunEvent>();
  /** Moves whose target was seen first, in arrival order (judged in pass 3). */
  readonly moves: RunEvent[] = [];
  private readonly runId: string;
  private readonly start: RunEvent;
  private readonly effects: Record<string, Effect>;

  constructor(runId: string, start: RunEvent, effects: Record<string, Effect>) {
    this.runId = runId;
    this.start = start;
    this.effects = effects;
  }

  pass(events: readonly RunEvent[], frozen: Frozen | null): void {
    const runId = this.runId;
    events.forEach((e, i) => {
      if (!RUN_EVENT_TYPES.includes(e.type))
        throw new Error(`unknown event type ${JSON.stringify(e.type)}`);
      const eid = lc(e.id);
      if (this.seen.has(eid)) return;
      this.seen.set(eid, e);
      if (e.type === 'finish') return;
      let reason: VoidReason | null;
      if (frozen !== null && i >= frozen.after) reason = frozen.reason;
      else if (e.type === 'start') reason = eid === runId ? null : 'merged';
      else if (e.type === 'stop') reason = this.stop(e);
      else if (e.type === 'discard') reason = this.discard(e);
      else if (e.type === 'reopen') reason = this.reopen(e);
      else if (e.type === 'remove') reason = this.remove(e);
      else if (e.type === 'move') {
        reason = this.move(e);
        if (reason === null) return; // its effect is pass 3's
      } else if (e.type === 'mark') {
        this.marks.push(e);
        return; // judged after pass 3 (run-epic.md §1.3)
      } else if (e.type === 'exclude') {
        reason = this.exclude(e);
        if (reason === null) return; // judged after pass 3 (run-epic.md §1.4)
      } else {
        this.accepted.push(e); // next, lap, skip, pause, resume
        return;
      }
      this.effects[eid] = effectOf(reason);
    });
  }

  /** The applied reopen that cleared the current terminal (lowercase id), if any. */
  get openReopenId(): string | null {
    return this.openReopen === null ? null : lc(this.openReopen[1].id);
  }

  /** The first occurrence of `id` (lowercase), for pass 3. */
  seenEvent(id: string): RunEvent | undefined {
    return this.seen.get(id);
  }

  /** Every applied role pair whose stop isn't removed: pass 3's walls (the gaps). */
  wallPairs(): RolePair[] {
    return this.roles.filter(([s]) => !this.removed.has(lc(s.id)));
  }

  /** Pass 2's roles: gap pauses of pairs whose stop isn't removed, and every gap resume. */
  gaps(): Role[] {
    return [
      ...this.roles
        .filter(([s]) => !this.removed.has(lc(s.id)))
        .map(([s]): Role => ({ role: 'gap_pause', at: s.at, id: lc(s.id) })),
      ...this.roles.map(([, r]): Role => ({ role: 'gap_resume', at: r.at, id: lc(r.id) })),
    ];
  }

  private stop(e: RunEvent): VoidReason | null {
    // An out-of-range stop is never a terminal, whenever it arrives (the server refuses it).
    if (e.at < this.start.at) return 'before_start';
    if (e.at > this.start.at + MAX_RUN_MS) return 'too_long';
    if (this.terminal !== null) return 'already_closed';
    this.terminal = e;
    this.openReopen = null; // a new terminal ends the reopen transaction
    return null;
  }

  private discard(e: RunEvent): VoidReason | null {
    if (this.terminal !== null) return 'already_closed';
    const pair = this.openReopen;
    if (pair === null) {
      this.terminal = e;
      return null;
    }
    // The terminal was cleared by a reopen: revert it (OQ-2).
    const [stop, reopen] = pair;
    this.openReopen = null;
    this.effects[lc(reopen.id)] = effectOf('reverted');
    this.terminal = stop;
    const activeAt = this.active.indexOf(pair);
    if (activeAt >= 0) {
      this.active.splice(activeAt, 1);
      return null; // no gap pause to restore
    }
    this.roles.splice(this.roles.indexOf(pair), 1);
    const removal = this.removed.get(lc(stop.id));
    if (removal !== undefined) {
      // The gap pause had been removed: the stop is a terminal again.
      this.effects[lc(stop.id)] = APPLIED;
      this.effects[lc(removal.id)] = effectOf('no_target');
      this.removed.delete(lc(stop.id));
    }
    return null; // the discard closed what the reopen opened
  }

  private reopen(e: RunEvent): VoidReason | null {
    const target = lc(e.target ?? '');
    const t = this.seen.get(target);
    if (t?.type !== 'stop') return 'no_target';
    if (this.terminal !== null && this.terminal.type === 'discard') return 'already_closed';
    if (this.terminal === null || lc(this.terminal.id) !== target) return 'not_stopped';
    if (e.at <= t.at) return 'stale';
    if (e.at > this.start.at + MAX_RUN_MS) return 'too_long';
    const pair: RolePair = [t, e];
    this.openReopen = pair;
    // run-epic.md §1.6: with gap "active" the pair is no gap pause and no wall, so the time
    // between the stop and the reopen is the open segment's own.
    (e.gap === 'active' ? this.active : this.roles).push(pair);
    this.terminal = null;
    return null;
  }

  /**
   * The `at` of the last applied reopen, by arrival (run-epic.md §1.6, `last_activity_at`): the
   * one the run is open by. A later stop ends it and a discard reverts it, so an earlier reopen
   * never counts again, whatever its `at`.
   */
  lastReopenAt(): number | null {
    return this.openReopen === null ? null : this.openReopen[1].at;
  }

  /**
   * Eligibility is by type and identity only: a pause, a lap, a mark (run-epic.md §1.3) or a
   * reopened stop, not yet removed, with `e.at` after it. There is no 7-day bound.
   */
  private remove(e: RunEvent): VoidReason | null {
    const target = lc(e.target ?? '');
    const t = this.seen.get(target);
    if (t === undefined || this.removed.has(target) || e.at <= t.at) return 'no_target';
    if (t.type === 'stop') {
      if (!this.roles.some(([s]) => lc(s.id) === target)) return 'no_target';
      this.effects[target] = effectOf('deleted'); // the gap pause goes; its reopen stays applied
    } else if (t.type !== 'pause' && t.type !== 'lap' && t.type !== 'mark') return 'no_target';
    this.removed.set(target, e);
    return null;
  }

  /**
   * run-epic.md §1.4, pass 1: the target must have arrived before it and be a start, a next or
   * a lap; else `no_target`, for good. An eligible one is judged after pass 3. (The server
   * refuses an exclude without `excluded`; one here is `no_target` rather than a throw.)
   */
  private exclude(e: RunEvent): VoidReason | null {
    const t = this.seen.get(lc(e.target ?? ''));
    if (t === undefined || e.excluded == null) return 'no_target';
    if (t.type !== 'start' && t.type !== 'next' && t.type !== 'lap') return 'no_target';
    this.excludes.push(e);
    return null;
  }

  /**
   * lap-move.md §3.3, pass 1: the target must have arrived BEFORE the move and be a next,
   * lap, pause or resume, or (run-epic.md §1.5) a mark, a stop or the run's own start (never
   * another move, a merged start or a skip); else `no_target`, for good. An eligible move is
   * judged in pass 3. (The server refuses a move without `to`; one here, from a malformed
   * queue, is `no_target` rather than a throw.)
   */
  private move(e: RunEvent): VoidReason | null {
    const target = lc(e.target ?? '');
    const t = this.seen.get(target);
    if (t === undefined || !MOVE_TARGET_TYPES.includes(t.type) || e.to == null) return 'no_target';
    if (t.type === 'start' && target !== this.runId) return 'no_target';
    this.moves.push(e);
    return null;
  }
}

/** A closed segment before labelling: its step (null for a lap), bounds and opener. */
interface Closed {
  step: TimerStep | null;
  started_at: number;
  ended_at: number;
  event_id: string | null;
  opened_by: OpenedBy | null;
  /** The lap type its opener named (run-epic.md §1.2). */
  named: string | null;
}

type Opener = [eventId: string | null, openedBy: OpenedBy | null];

/**
 * Pass 2's state: the open segment, the steps still to come, what has closed, the open
 * pause and its owner, and the ghost boundaries of removed laps.
 */
class Clock {
  private readonly pending: TimerStep[];
  private openStep: TimerStep | null; // null: a lap
  private openStart: number;
  private openEvent: Opener = [null, 'start'];
  /** The lap type the open segment's opener named. */
  private openNamed: string | null = null;
  private closed: Closed[] = [];
  private readonly skipped: string[] = [];
  private pauses: Pause[] = [];
  private pausedSince: number | null = null;
  private pauseId: string | null = null;
  /** The open pause's start provenance: its user pause, or null (a gap began it). */
  private startId: string | null = null;
  /** `[lap.at, remove.at]` of removed lap boundaries (timers2.md §3.5). */
  private readonly ghosts: [number, number][] = [];
  private readonly laps: readonly LapType[];
  /** Target id (lowercase) → the remove that applied (pass 1's). */
  private readonly removed: ReadonlyMap<string, RunEvent>;

  constructor(timer: FoldTimer, startedAt: number, removed: ReadonlyMap<string, RunEvent>) {
    this.removed = removed;
    this.pending = [...timer.steps];
    this.laps = timer.laps ?? [];
    this.openStep = this.pop();
    this.openStart = startedAt;
  }

  /** The next step, or a lap once the steps run out. */
  private pop(): TimerStep | null {
    return this.pending.shift() ?? null;
  }

  /**
   * §3.5: the closed segments plus the removed boundaries a device tapping at `at` still
   * saw (removed later than `at`).
   */
  private expectedSeg(at: number): number {
    let n = this.closed.length;
    for (const [lapAt, removedAt] of this.ghosts) if (lapAt < at && at < removedAt) n += 1;
    return n;
  }

  private close(
    at: number,
    then: TimerStep | null,
    opener: Opener,
    named: string | null = null,
  ): void {
    const [eventId, openedBy] = this.openEvent;
    this.closed.push({
      step: this.openStep,
      started_at: this.openStart,
      ended_at: at,
      event_id: eventId,
      opened_by: openedBy,
      named: this.openNamed,
    });
    this.openStep = then;
    this.openStart = at;
    this.openEvent = opener;
    this.openNamed = named;
  }

  /** Whether a pause is open. */
  get isPaused(): boolean {
    return this.pausedSince !== null;
  }

  /**
   * Close the open pause at `at`; `endId` is the user resume that ended it (null: a gap
   * resume or the stop).
   */
  endPause(at: number, endId: string | null = null): void {
    if (this.pausedSince === null) return;
    this.pauses.push({
      start: this.pausedSince,
      end: at,
      id: this.pauseId,
      start_id: this.startId,
      end_id: endId,
    });
    this.pausedSince = null;
    this.pauseId = null;
    this.startId = null;
  }

  /** A gap pause or gap resume in range (timers2.md §3.4). */
  role(role: Role): void {
    if (role.role === 'gap_pause') {
      if (this.pausedSince === null) {
        this.pausedSince = role.at;
        this.startId = null; // a gap began it
      }
      // The gap OWNS the open pause (its start_id stays): a user resume inside it is stale.
      this.pauseId = role.id;
    } else {
      this.endPause(role.at); // ends WHATEVER pause is open
    }
  }

  /** Apply one in-range event; its void reason, or null when it applied. */
  apply(e: RunEvent): VoidReason | null {
    const eid = lc(e.id);
    const removal = this.removed.get(eid);
    if (removal !== undefined) {
      // A deleted boundary or pause.
      if (e.type === 'lap' && e.seg === this.expectedSeg(e.at))
        this.ghosts.push([e.at, removal.at]);
      return 'deleted';
    }
    if (
      (e.type === 'next' || e.type === 'lap' || e.type === 'skip') &&
      e.seg !== this.expectedSeg(e.at)
    )
      return 'stale';
    switch (e.type) {
      case 'next':
        this.close(e.at, this.pop(), [eid, 'next']);
        return null;
      case 'lap':
        this.close(e.at, null, [eid, 'lap'], e.lap_type ?? null);
        return null;
      case 'skip':
        return this.skip(e.step);
      case 'pause':
        if (this.pausedSince !== null) return 'already_paused';
        this.pausedSince = e.at;
        this.pauseId = eid;
        this.startId = eid;
        return null;
      case 'resume': {
        const named = lc(e.pause_id ?? '');
        if (this.removed.has(named)) return 'deleted';
        if (this.pausedSince === null) return 'not_paused';
        if (named !== this.pauseId) return 'stale'; // it ends an older pause, or one the gap took over
        this.endPause(e.at, eid);
        return null;
      }
      default: // start, stop, discard, finish, reopen, remove, move, mark and exclude never reach pass 2
        throw new Error(`unexpected ${e.type} in pass 2`);
    }
  }

  private skip(step: string | null): VoidReason | null {
    if (this.openStep !== null) {
      if (step !== this.openStep.key) return 'stale';
      this.skipped.push(this.openStep.key);
      this.openStep = this.pop(); // relabel the open segment: no time moves
      return null;
    }
    const head = this.pending[0];
    if (head === undefined) return 'no_step';
    if (step !== head.key) return 'stale';
    this.skipped.push(head.key);
    this.pending.shift();
    return null;
  }

  /**
   * Pass 3 (lap-move.md §3.3, run-epic.md §1.5): judge each move in arrival order against the
   * current instants and retime the boundary, pause edge, start, stop or mark it names, then
   * rebuild the segments and pauses from the final instants. Runs after pass 2 (and the stop's
   * end of an open pause) and before the terminal closes the open segment. Returns the final
   * instants (for the windows): `b0` and `bEnd` are the run's start and end after any move.
   */
  retime(
    startedAt: number,
    arrival: Arrival,
    walls: readonly Wall[],
    stop: RunEvent | null,
    stopEndedPause: boolean,
    effects: Record<string, Effect>,
  ): Retime {
    const r = new Retime(
      {
        closed: this.closed,
        openStart: this.openStart,
        openEventId: this.openEvent[0],
        pauses: this.pauses,
        pausedSince: this.pausedSince,
        startId: this.startId,
      },
      startedAt,
      walls,
      stop,
      stopEndedPause,
      arrival.marks,
    );
    if (arrival.moves.length === 0) return r;
    for (const m of arrival.moves) effects[lc(m.id)] = r.move(m, arrival, this.removed);
    // Rebuild every segment and pause from the final instants.
    const b = r.b;
    this.closed = this.closed.map((c, k) => ({
      ...c,
      started_at: k === 0 ? r.b0 : (b[k - 1] ?? c.started_at),
      ended_at: b[k] ?? c.ended_at,
    }));
    this.openStart = b.at(-1) ?? r.b0;
    this.pauses = this.pauses.map((p, j) => {
      const [start, end] = r.edges[j] ?? [p.start, p.end];
      return { ...p, start, end: end ?? p.end };
    });
    const open = r.edges.at(-1);
    if (this.pausedSince !== null && open !== undefined) this.pausedSince = open[0];
    return r;
  }

  /**
   * `startedAt` and `stoppedAt` are the run's start and its terminal stop's instant after any
   * move (pass 3).
   */
  state(
    runId: string,
    startedAt: number,
    stoppedAt: number | null,
    terminal: RunEvent | null,
    arrival: Arrival,
    marks: readonly RunMark[],
    effects: Record<string, Effect>,
  ): RunState {
    let status: FoldStatus;
    let endedAt: number | null = null;
    let terminalId: string | null = null;
    let autoEnded = false;
    if (terminal !== null && terminal.type === 'stop' && stoppedAt !== null) {
      this.close(stoppedAt, null, [null, null]);
      status = 'stopped';
      endedAt = stoppedAt;
      terminalId = lc(terminal.id);
      autoEnded = terminal.auto === true;
    } else if (terminal !== null) {
      status = 'discarded';
      this.pausedSince = null;
      this.pauseId = null;
      this.startId = null;
    } else {
      status = this.pausedSince !== null ? 'paused' : 'running';
    }

    const isOpen = status === 'running' || status === 'paused';

    // run-epic.md §1.4: each exclude in arrival order; the last applied one of a target wins.
    // A segment is known by its opener: the run id for the start's.
    const openers = new Set(this.closed.map((c) => c.event_id ?? runId));
    if (isOpen) openers.add(this.openEvent[0] ?? runId);
    const flags = new Map<string, boolean>();
    for (const x of arrival.excludes) {
      const target = lc(x.target ?? '');
      if (this.removed.has(target)) effects[lc(x.id)] = effectOf('deleted');
      else if (!openers.has(target))
        effects[lc(x.id)] = effectOf('no_target'); // a stale tap opened nothing
      else {
        flags.set(target, x.excluded === true);
        effects[lc(x.id)] = APPLIED;
      }
    }
    // The segment an automatic stop closed is excluded unless a flag says otherwise (§1.6).
    const stuck = autoEnded ? this.closed.at(-1) : undefined;
    if (stuck !== undefined) {
      const opener = stuck.event_id ?? runId;
      if (!flags.has(opener)) flags.set(opener, true);
    }

    const walk = new LapWalk(this.laps);
    const segments = toSegments(
      this.closed,
      this.pauses,
      walk,
      this.pausedSince,
      this.closed.map((c) => flags.get(c.event_id ?? runId) ?? false),
    );
    const lapCount = segments.filter((s) => s.kind === 'lap').length;
    let open: OpenSegment | null = null;
    let nextLapType: string | null = null;
    let lastActivityAt: number | null = null;
    if (isOpen) {
      const step = this.openStep;
      const [lapType, label] = step === null ? walk.take(this.openNamed) : [null, step.label];
      open = {
        index: this.closed.length,
        kind: step === null ? 'lap' : 'step',
        step: step === null ? null : step.key,
        label,
        started_at: this.openStart,
        lap_type: lapType,
        excluded: flags.get(this.openEvent[0] ?? runId) ?? false,
        event_id: this.openEvent[0],
        opened_by: this.openEvent[1],
      };
      nextLapType = walk.nextKey(); // the lap an unnamed `lap` tap would open now
      // run-epic.md §1.6: the open segment's start, the last closed pause's end, the last
      // applied reopen.
      const reopened = arrival.lastReopenAt();
      lastActivityAt = Math.max(
        this.openStart,
        ...this.pauses.map((p) => p.end),
        ...(reopened === null ? [] : [reopened]),
      );
    }
    return {
      status,
      started_at: startedAt,
      ended_at: endedAt,
      open,
      open_event_id: open !== null ? this.openEvent[0] : null,
      next_step: open !== null ? (this.pending[0]?.key ?? null) : null,
      paused_since: this.pausedSince,
      segments,
      skipped: [...this.skipped],
      pauses: [...this.pauses],
      effects: { ...effects },
      terminal_id: terminalId,
      next_lap_type: nextLapType,
      lap_count: lapCount,
      marks: [...marks],
      last_activity_at: lastActivityAt,
      ...(autoEnded ? { auto_ended: true } : {}),
    };
  }
}

/** A gap `[S.at, R.at]` of a role pair whose stop isn't removed: pass 3's wall. */
type Wall = readonly [s: number, r: number];

/** What a move retimes: boundary `b[k]`, or pause `edges[k]`'s start or end. */
type Mark = readonly ['b' | 'start' | 'end', number];

/** What pass 3 reads of pass 2's clock. */
interface Folded {
  closed: readonly Closed[];
  openStart: number;
  openEventId: string | null;
  pauses: readonly Pause[];
  pausedSince: number | null;
  startId: string | null;
}

/**
 * Pass 3's instants (lap-move.md §3.3). `b[i]` is boundary `b_{i+1}`, the opener of segment
 * `i + 1` (the closed segments', then the open one's); `edges[j]` is folded pause `P_j`'s
 * `[start, end]` in time order, gap pauses included, the open one last with end null.
 * `walls` are the in-range gaps `[S.at, R.at]` whose gap pause isn't removed; `bEnd` is the
 * terminal stop's instant (unbounded otherwise). Fold v6 (run-epic.md §1.5): `b0` and `bEnd`
 * move too, and so does each mark's instant (`markAt`).
 */
class Retime {
  private readonly originalStart: number;
  b0: number;
  bEnd: number;
  private readonly terminalId: string | null;
  /** The pause the terminal stop ended (a run stopped while paused): its end IS the stop. */
  private readonly stopPause: number | null;
  /** Each mark's instant (lowercase id), after any move. */
  readonly markAt = new Map<string, number>();
  readonly walls: readonly Wall[];
  readonly b: number[];
  readonly edges: [number, number | null][];
  /** Target id (lowercase) → what a move of it retimes. By provenance only, never by owner. */
  readonly movable = new Map<string, Mark>();

  constructor(
    clock: Folded,
    startedAt: number,
    walls: readonly Wall[],
    stop: RunEvent | null,
    stopEndedPause: boolean,
    marks: readonly RunEvent[],
  ) {
    this.originalStart = startedAt;
    this.b0 = startedAt;
    this.bEnd = stop === null ? Infinity : stop.at;
    this.terminalId = stop === null ? null : lc(stop.id);
    this.stopPause = stopEndedPause ? clock.pauses.length - 1 : null;
    for (const e of marks) if (!this.markAt.has(lc(e.id))) this.markAt.set(lc(e.id), e.at);
    this.walls = walls;
    // With no closed segment, the open one is segment 0 (the start's): no boundary.
    const hasOpen = clock.closed.length > 0;
    const later = clock.closed.slice(1);
    this.b = [...later.map((c) => c.started_at), ...(hasOpen ? [clock.openStart] : [])];
    const ids = [...later.map((c) => c.event_id), ...(hasOpen ? [clock.openEventId] : [])];
    this.edges = clock.pauses.map((p): [number, number | null] => [p.start, p.end]);
    if (clock.pausedSince !== null) this.edges.push([clock.pausedSince, null]);
    ids.forEach((id, i) => {
      if (id !== null) this.movable.set(id, ['b', i]);
    });
    clock.pauses.forEach((p, j) => {
      if (p.start_id !== null) this.movable.set(p.start_id, ['start', j]);
      if (p.end_id !== null) this.movable.set(p.end_id, ['end', j]);
    });
    if (clock.pausedSince !== null && clock.startId !== null)
      this.movable.set(clock.startId, ['start', clock.pauses.length]);
  }

  /**
   * Every gap is a wall: its S.at when `x` is in it (S.at <= x <= R.at), its R.at when it
   * lies before `x`; the nearest one below.
   */
  wallLo(x: number): number {
    let lo = -Infinity;
    for (const [s, r] of this.walls)
      lo = Math.max(lo, s <= x && x <= r ? s : r < x ? r : -Infinity);
    return lo;
  }

  wallHi(x: number): number {
    let hi = Infinity;
    for (const [s, r] of this.walls) hi = Math.min(hi, s <= x && x <= r ? r : s > x ? s : Infinity);
    return hi;
  }

  /** The instant a mark names now. */
  instant([kind, k]: Mark): number {
    if (kind === 'b') return this.b[k] ?? NaN;
    const [start, end] = this.edges[k] ?? [NaN, null];
    return kind === 'start' ? start : (end ?? NaN);
  }

  /** The open interval `(lo, hi)` a move of this boundary or edge must land in. */
  window([kind, k]: Mark): [lo: number, hi: number] {
    const { b, edges } = this;
    if (kind === 'b') {
      const x = b[k] ?? NaN;
      const lo = Math.max(k > 0 ? (b[k - 1] ?? NaN) : this.b0, this.wallLo(x));
      return [lo, Math.min(k + 1 < b.length ? (b[k + 1] ?? NaN) : this.bEnd, this.wallHi(x))];
    }
    const [start, end] = edges[k] ?? [NaN, null];
    if (kind === 'start') {
      const previousEnd = k > 0 ? (edges[k - 1]?.[1] ?? null) : null;
      const lo = Math.max(this.b0, previousEnd ?? -Infinity, this.wallLo(start));
      return [lo, Math.min(end ?? Infinity, this.bEnd, this.wallHi(start))];
    }
    if (end === null) throw new Error('an open pause has no end to move');
    const nextStart = k + 1 < edges.length ? (edges[k + 1]?.[0] ?? NaN) : Infinity;
    return [Math.max(start, this.wallLo(end)), Math.min(nextStart, this.bEnd, this.wallHi(end))];
  }

  /** Judge one move against the current instants; retime its target when it applies. */
  move(m: RunEvent, arrival: Arrival, removed: ReadonlyMap<string, RunEvent>): Effect {
    const target = lc(m.target ?? '');
    const t = arrival.seenEvent(target);
    if (removed.has(target) || (t?.type === 'resume' && removed.has(lc(t.pause_id ?? ''))))
      return effectOf('deleted');
    const to = m.to ?? NaN; // pass 1 refuses a move without one
    // run-epic.md §1.5, §1.3: the start, the stop and a mark.
    if (t?.type === 'start') return effectOf(this.moveStart(to, m.at));
    if (t?.type === 'stop') return effectOf(this.moveStop(target, to, m.at));
    if (t?.type === 'mark') return effectOf(this.moveMark(target, to, m.at));
    const mark = this.movable.get(target);
    // A stale or void tap, a resume that ended nothing, a gap's edge.
    if (mark === undefined) return effectOf('no_target');
    const [lo, hi] = this.window(mark);
    // Nothing happens later than 7 days after the start event, moved or tapped (§5 `too_long`,
    // run-epic.md §1.6): the automatic stop, like any stop, must fit after every boundary.
    if (!(lo < to && to < hi) || to > m.at || to > this.originalStart + MAX_RUN_MS) {
      return effectOf('out_of_range');
    }
    const [kind, k] = mark;
    if (kind === 'b') this.b[k] = to;
    else {
      const edge = this.edges[k];
      if (edge) {
        if (kind === 'start') edge[0] = to;
        else edge[1] = to;
      }
    }
    return APPLIED;
  }

  /**
   * run-epic.md §1.5: the start, to after the original start less 24 hours and before the
   * first boundary, the first pause, the first gap, the end and the move's own stamp; the run
   * stays within 7 days.
   */
  private moveStart(to: number, movedAt: number): VoidReason | null {
    const hi = Math.min(
      this.b[0] ?? Infinity,
      this.edges[0]?.[0] ?? Infinity,
      ...this.walls.map(([s]) => s),
      this.bEnd,
      movedAt,
    );
    if (!(this.originalStart - START_MOVE_BACK_MS < to && to < hi)) return 'out_of_range';
    if (this.bEnd !== Infinity && this.bEnd - to > MAX_RUN_MS) return 'out_of_range';
    this.b0 = to;
    return null;
  }

  /**
   * run-epic.md §1.5: the current terminal stop only (a reopened stop is a gap edge), to after
   * the last boundary, the last pause and the last gap and before the move's own stamp; the
   * run stays within 7 days. The pause that stop ended ends with it: its start is the bound,
   * and its end follows.
   */
  private moveStop(target: string, to: number, movedAt: number): VoidReason | null {
    if (target !== this.terminalId) return 'no_target';
    let lo = this.b.at(-1) ?? this.b0;
    const lastEdge = this.edges.at(-1);
    if (lastEdge !== undefined) {
      const [start, end] = lastEdge;
      const last = this.edges.length - 1 === this.stopPause;
      lo = Math.max(lo, last || end === null ? start : end);
    }
    lo = Math.max(lo, ...this.walls.map(([, r]) => r));
    if (!(lo < to && to < movedAt) || to - this.b0 > MAX_RUN_MS) return 'out_of_range';
    this.bEnd = to;
    const edge = this.stopPause === null ? undefined : this.edges[this.stopPause];
    if (edge !== undefined) edge[1] = to;
    return null;
  }

  /**
   * run-epic.md §1.3: a mark, to inside the run and before the move's own stamp. Gaps are no
   * walls for a mark.
   */
  private moveMark(target: string, to: number, movedAt: number): VoidReason | null {
    if (!(this.b0 < to && to < Math.min(this.bEnd, movedAt))) return 'out_of_range';
    this.markAt.set(target, to);
    return null;
  }
}

/**
 * How much of `[start, end)` the pauses cover. `openPause` is the start of a pause not
 * resumed yet, which covers up to `end` (measured to `end`: no "not resumed" sentinel).
 */
export function overlap(
  start: number,
  end: number,
  pauses: readonly Pause[],
  openPause: number | null = null,
): number {
  let paused = 0;
  for (const p of pauses) paused += Math.max(0, Math.min(end, p.end) - Math.max(start, p.start));
  return openPause === null ? paused : paused + Math.max(0, end - Math.max(start, openPause));
}

/**
 * Closed segments with their labels and lap types (`walk`, run-epic.md §1.2) and their
 * `excluded` flags (one per segment; none given: all false). Pauses stay whole; each segment's
 * paused_ms is its overlap with them (T5).
 */
function toSegments(
  closed: readonly Closed[],
  pauses: readonly Pause[],
  walk: LapWalk,
  openPause: number | null,
  excluded: readonly boolean[] = [],
): Segment[] {
  return closed.map((c, i) => {
    let lapType: string | null = null;
    let label: string;
    if (c.step === null) {
      [lapType, label] = walk.take(c.named);
    } else {
      label = c.step.label;
    }
    const paused = overlap(c.started_at, c.ended_at, pauses, openPause);
    return {
      kind: c.step === null ? 'lap' : 'step',
      step: c.step === null ? null : c.step.key,
      label,
      started_at: c.started_at,
      ended_at: c.ended_at,
      active_ms: c.ended_at - c.started_at - paused,
      paused_ms: paused,
      lap_type: lapType,
      event_id: c.event_id,
      opened_by: c.opened_by,
      excluded: excluded[i] ?? false,
    };
  });
}

// --- timing ------------------------------------------------------------------------------

/**
 * §9.1: the version has no steps, or every one of its steps has a segment and none was
 * skipped. A run stopped before it reached its last step is not complete.
 */
export function isComplete(
  steps: readonly TimerStep[],
  segments: readonly Segment[],
  skipped: readonly string[],
): boolean {
  const done = new Set(segments.map((s) => s.step));
  return skipped.length === 0 && steps.every((step) => done.has(step.key));
}

/**
 * A stopped run's `Timing`: exactly its fold state (§4.3). `timer` is the run version's,
 * the one it was folded over.
 */
export function projectTiming(state: RunState, timer: FoldTimer): Timing {
  if (state.status !== 'stopped' || state.ended_at === null)
    throw new Error('only a stopped run has a timing');
  const paused = state.pauses.reduce((sum, p) => sum + p.end - p.start, 0);
  return {
    started_at: state.started_at,
    ended_at: state.ended_at,
    active_ms: state.ended_at - state.started_at - paused,
    paused_ms: paused,
    complete: isComplete(timer.steps, state.segments, state.skipped),
    edited: false,
    segments: state.segments,
    skipped: state.skipped,
    pauses: state.pauses,
    terminal_id: state.terminal_id,
    marks: state.marks,
    auto_ended: state.auto_ended === true,
  };
}

// --- wire --------------------------------------------------------------------------------

/** An event as served. A level-3 server sends none of fold v6's fields (run-epic.md §1.1):
 * they read null, as a level-4 server sends them for an event that has none. */
export function eventFromWire(e: RunEventWire): RunEvent {
  const { to, ...rest } = e;
  const old: Partial<RunEventWire> = e;
  return {
    ...rest,
    lap_type: old.lap_type ?? null,
    label: old.label ?? null,
    kind: old.kind ?? null,
    excluded: old.excluded ?? null,
    gap: old.gap ?? null,
    auto: old.auto ?? null,
    at: parseInstant(e.at),
    ...(to != null ? { to: parseInstant(to) } : {}),
  };
}

const segmentToWire = (s: Segment): SegmentWire => ({
  ...s,
  started_at: formatInstant(s.started_at),
  ended_at: formatInstant(s.ended_at),
});
/** A segment as served or stored; the v2 fields of a pre-v2 one read null (timers2.md §3.3). */
const segmentFromWire = (s: StoredSegmentWire): Segment => ({
  ...s,
  started_at: parseInstant(s.started_at),
  ended_at: parseInstant(s.ended_at),
  lap_type: s.lap_type ?? null,
  event_id: s.event_id ?? null,
  opened_by: s.opened_by ?? null,
  excluded: s.excluded ?? false,
});
const markToWire = (m: RunMark): MarkWire => ({ ...m, at: formatInstant(m.at) });
const markFromWire = (m: MarkWire): RunMark => ({ ...m, at: parseInstant(m.at) });
const pauseToWire = (p: Pause): PauseWire => ({
  start: formatInstant(p.start),
  end: formatInstant(p.end),
  id: p.id,
  start_id: p.start_id,
  end_id: p.end_id,
});
/** A pause as served or stored: a pre-v2 one's id, a pre-v5 one's provenance, read null. */
const pauseFromWire = (p: StoredPauseWire): Pause => ({
  start: parseInstant(p.start),
  end: parseInstant(p.end),
  id: p.id ?? null,
  start_id: p.start_id ?? null,
  end_id: p.end_id ?? null,
});

/** `RunState` as the API carries it (§4.3, timers2.md §3.3). */
export function stateToWire(state: RunState): RunStateWire {
  const wire: RunStateWire & Pick<RunState, 'reopen_id' | 'open_event_id' | 'auto_ended'> = {
    ...state,
    started_at: formatInstant(state.started_at),
    ended_at: state.ended_at === null ? null : formatInstant(state.ended_at),
    open:
      state.open === null
        ? null
        : { ...state.open, started_at: formatInstant(state.open.started_at) },
    paused_since: state.paused_since === null ? null : formatInstant(state.paused_since),
    segments: state.segments.map(segmentToWire),
    skipped: [...state.skipped],
    effects: { ...state.effects },
    pauses: state.pauses.map(pauseToWire),
    marks: state.marks.map(markToWire),
    last_activity_at:
      state.last_activity_at === null ? null : formatInstant(state.last_activity_at),
  };
  delete wire.reopen_id; // not on the wire
  delete wire.open_event_id;
  delete wire.auto_ended;
  return wire;
}

/**
 * The API's `RunState` in integer milliseconds. A `finishing` run is `stopped` to the
 * fold (the server decides `finishing`, §3.5).
 */
export function stateFromWire(state: RunStateWire): RunState {
  // A level-3 server's state has none of fold v6's fields (run-epic.md §1.1): no marks, no
  // last activity, and an open segment without its flag and opener.
  const old: Partial<RunStateWire> = state;
  const openOld: Partial<NonNullable<RunStateWire['open']>> = state.open ?? {};
  return {
    ...state,
    status: state.status === 'finishing' ? 'stopped' : state.status,
    started_at: parseInstant(state.started_at),
    ended_at: state.ended_at === null ? null : parseInstant(state.ended_at),
    open:
      state.open === null
        ? null
        : {
            ...state.open,
            started_at: parseInstant(state.open.started_at),
            excluded: openOld.excluded ?? false,
            event_id: openOld.event_id ?? null,
            opened_by: openOld.opened_by ?? null,
          },
    paused_since: state.paused_since === null ? null : parseInstant(state.paused_since),
    segments: state.segments.map(segmentFromWire),
    skipped: [...state.skipped],
    pauses: state.pauses.map(pauseFromWire),
    effects: { ...state.effects },
    marks: (old.marks ?? []).map(markFromWire),
    last_activity_at: old.last_activity_at == null ? null : parseInstant(old.last_activity_at),
  };
}

export function timingToWire(t: Timing): TimingWire {
  return {
    ...t,
    started_at: formatInstant(t.started_at),
    ended_at: formatInstant(t.ended_at),
    segments: t.segments.map(segmentToWire),
    pauses: t.pauses.map(pauseToWire),
    marks: t.marks.map(markToWire),
  };
}

/**
 * A served or stored `entries.timing` in integer milliseconds. A pre-v2 stored timing's
 * `terminal_id`, lap types, segment event ids and pause ids read null (timers2.md §3.3).
 */
export function timingFromWire(t: StoredTimingWire): Timing {
  return {
    ...t,
    started_at: parseInstant(t.started_at),
    ended_at: parseInstant(t.ended_at),
    segments: t.segments.map(segmentFromWire),
    pauses: t.pauses.map(pauseFromWire),
    terminal_id: t.terminal_id ?? null,
    marks: (t.marks ?? []).map(markFromWire),
    auto_ended: t.auto_ended ?? false,
  };
}
