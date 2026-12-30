/**
 * Timed-topic models (timers.md §2, §4.3, §9.2; timers2.md §1, §3.3, §7.4).
 *
 * Two shapes for each thing that carries instants: the wire form (`…Wire`: date-time
 * strings, as the API sends them) and the folded form (epoch milliseconds, integers), which
 * is what the fold and the stats work on. Field names follow the API (snake_case), so the
 * two differ only in their instants. The run endpoints aren't in the generated client yet;
 * these are the shapes the spec gives them.
 */

export type RunEventType =
  | 'start'
  | 'next'
  | 'lap'
  | 'skip'
  | 'pause'
  | 'resume'
  | 'stop'
  | 'finish'
  | 'discard'
  | 'reopen'
  | 'remove'
  | 'move'
  // run-epic.md §1.3, §1.4 (api_level 4)
  | 'mark'
  | 'exclude';

export const RUN_EVENT_TYPES: readonly RunEventType[] = [
  'start',
  'next',
  'lap',
  'skip',
  'pause',
  'resume',
  'stop',
  'finish',
  'discard',
  'reopen',
  'remove',
  'move',
  'mark',
  'exclude',
];

/**
 * What a `move` may name (lap-move.md §3.3): a boundary's opener or a user pause edge; and
 * (fold v6, run-epic.md §1.5, §1.3) a mark, the run's own start and its terminal stop.
 */
export const MOVE_TARGET_TYPES: readonly RunEventType[] = [
  'next',
  'lap',
  'pause',
  'resume',
  'mark',
  'start',
  'stop',
];

export type VoidReason =
  | 'merged'
  | 'already_closed'
  | 'run_edited'
  | 'entry_deleted'
  | 'before_start'
  | 'after_stop'
  | 'too_long'
  | 'stale'
  | 'no_step'
  | 'already_paused'
  | 'not_paused'
  | 'reverted'
  | 'not_stopped'
  | 'deleted'
  | 'no_target'
  | 'out_of_range';

/** The void reasons the server decides outside the fold (§4.4), for `Frozen`. */
export type FrozenReason = 'run_edited' | 'entry_deleted' | 'already_closed';

/** A run's status on the server (§2.2). The fold itself never says `finishing` (§3.5). */
export type RunStatus = 'running' | 'paused' | 'finishing' | 'stopped' | 'discarded';
export type FoldStatus = Exclude<RunStatus, 'finishing'>;

export type SegmentKind = 'step' | 'lap';

/**
 * `topic_versions.timer` (timers.md §2.1, timers2.md §1.1 Timer v2); `null` on an untimed
 * version. Tolerant of the v1 shape the API still accepts (§1.4): `laps`, `variables` and
 * every `alerts` list may be missing and then mean `[]`. Output from a v2 server always
 * carries them.
 */
export interface TimerAlert {
  key: string;
  label: string;
  /** An expression (timers2.md §2) over the timer's variables. */
  at: string;
  /**
   * `at` evaluated by the server, in milliseconds: output only, so an input timer may
   * leave it out (the server ignores a sent value and fills its own).
   */
  at_ms?: number;
}
export interface TimerStep {
  key: string;
  label: string;
  alerts?: TimerAlert[];
}
/** A lap type (§1.1): laps cycle through a timer's lap types, "Run 1, Rest 1, Run 2". */
export interface LapType {
  key: string;
  label: string;
  alerts?: TimerAlert[];
  /** The type's target per run, in ms (run-epic.md §1.7); null or absent: none. */
  target_ms?: number | null;
}
export interface TimerVariable {
  name: string;
  ms: number;
}
export interface Timer {
  steps: TimerStep[];
  laps?: LapType[];
  variables?: TimerVariable[];
  /** run-epic.md §1.6: the automatic end and what a run is called; null or absent: none. */
  auto_end_ms?: number | null;
  run_noun?: string | null;
}
/** What the fold reads of a timer (timers2.md §3.1): its steps and lap types. */
export interface FoldTimer {
  readonly steps: readonly TimerStep[];
  readonly laps?: readonly LapType[];
}

/**
 * One stored tap (§3.2). `seg` is set for next, lap and skip, `step` for skip, `pause_id`
 * for resume, `target` for reopen (a stop's id), remove (a pause's, lap's or reopened
 * stop's id) (timers2.md §3.4) and move (a next, lap, pause or resume id), `to` for move
 * only: the boundary's new instant, epoch ms (lap-move.md §3.2). `target` and `to` may be
 * left out on the other types. The level-4 fields (run-epic.md §1.1) may be left out too:
 * `lap_type` for a lap that names its type, `label` and `kind` for a mark (a `kind` this
 * client doesn't know is a plain mark), `excluded` for an exclude, `gap` for a reopen, `auto`
 * for a stop the server made.
 */
export interface RunEvent {
  id: string;
  type: RunEventType;
  at: number;
  seg: number | null;
  step: string | null;
  pause_id: string | null;
  target?: string | null;
  to?: number | null;
  lap_type?: string | null;
  label?: string | null;
  kind?: string | null;
  excluded?: boolean | null;
  gap?: 'pause' | 'active' | null;
  auto?: boolean | null;
}
export interface RunEventWire extends Omit<RunEvent, 'at' | 'to'> {
  at: string;
  to?: string | null;
}

/** Events from arrival index `after` on are void with `reason` and not folded (§4.4). */
export interface Frozen {
  after: number;
  reason: FrozenReason;
}

export interface Effect {
  effect: 'applied' | 'void';
  reason: VoidReason | null;
}

/**
 * `id` is the pause's owner at its end: the `pause` event's id, or a gap's stop id (a gap
 * pause, or a user pause a gap took over); null on a pre-v2 stored timing and after an edit
 * (timers2.md §3.3). `start_id` and `end_id` are the edges' provenance (fold v5,
 * lap-move.md §3.2, §3.3): the user `pause` that began it (null when a gap began it) and the
 * user `resume` that ended it (null when a gap resume or the stop ended it); both null on a
 * pre-v5 stored timing and after an edit. Only an edge with a provenance id is movable.
 */
export interface Pause {
  start: number;
  end: number;
  id: string | null;
  start_id: string | null;
  end_id: string | null;
}
export interface PauseWire {
  start: string;
  end: string;
  id: string | null;
  start_id: string | null;
  end_id: string | null;
}

/** The type of the event that opened a segment (timers2.md §3.3); `skip` is reserved. */
export type OpenedBy = 'start' | 'next' | 'lap' | 'skip';

/**
 * A closed segment. `lap_type` is the lap type's key (null for a step or an untyped lap);
 * `event_id` and `opened_by` name the event that opened it (null and `start` for the first
 * segment; both null on a pre-v2 stored timing and after an edit) (timers2.md §3.2, §3.3).
 */
export interface Segment {
  kind: SegmentKind;
  step: string | null;
  label: string;
  started_at: number;
  ended_at: number;
  active_ms: number;
  paused_ms: number;
  lap_type: string | null;
  event_id: string | null;
  opened_by: OpenedBy | null;
  /** Bad data (run-epic.md §1.4); false on a pre-v6 stored timing. */
  excluded: boolean;
}
export interface SegmentWire extends Omit<Segment, 'started_at' | 'ended_at'> {
  started_at: string;
  ended_at: string;
}

export interface OpenSegment {
  index: number;
  kind: SegmentKind;
  step: string | null;
  label: string;
  started_at: number;
  lap_type: string | null;
  excluded: boolean;
  /** Its opener, as a closed segment's: null and `start` for the start's segment. */
  event_id: string | null;
  opened_by: OpenedBy | null;
}
export interface OpenSegmentWire extends Omit<OpenSegment, 'started_at'> {
  started_at: string;
}

/**
 * An applied mark (run-epic.md §1.3): its event id, its instant, its label and its kind. `kind`
 * is an open string: one this client doesn't know is a plain mark.
 */
export interface Mark {
  id: string;
  at: number;
  label: string | null;
  kind: string;
}
export interface MarkWire extends Omit<Mark, 'at'> {
  at: string;
}

/**
 * The fold's output (§4.3, timers2.md §3.3), plus the run's start and (when stopped) end.
 * `segments`, `skipped` and `pauses` are the closed ones; an open pause is `paused_since`.
 * `effects` maps each lowercase event id to its effect; `finish` events have none.
 * `terminal_id` is the applied stop that closed the run (null while open, after a reopen
 * and for a discarded run); `next_lap_type` the type of the lap a `lap` tap would open now
 * (null when untyped or not open); `lap_count` the closed lap segments.
 */
export interface RunState {
  status: FoldStatus;
  started_at: number;
  ended_at: number | null;
  open: OpenSegment | null;
  next_step: string | null;
  paused_since: number | null;
  readonly segments: readonly Segment[];
  readonly skipped: readonly string[];
  readonly pauses: readonly Pause[];
  readonly effects: Readonly<Record<string, Effect>>;
  terminal_id: string | null;
  next_lap_type: string | null;
  lap_count: number;
  /** Applied marks, by instant then id (run-epic.md §1.3). */
  readonly marks: readonly Mark[];
  /**
   * The latest instant something happened in an open run (run-epic.md §1.6): the open
   * segment's start, the last closed pause's end or the last applied reopen's `at`; null once
   * the run is closed.
   */
  last_activity_at: number | null;
  /**
   * Not on the wire: the terminal is an automatic stop (run-epic.md §1.6). The fold sets it
   * (absent: false) and `projectTiming` carries it to `Timing.auto_ended`, which is served.
   */
  auto_ended?: boolean;
  /**
   * Not on the wire (as iOS's `RunState.reopenId`): the applied reopen that cleared the
   * current terminal of an open run, so a discard now reverts it (timers2.md §3.4, §4.1;
   * active-surfaces.md §1.2 row 10). Null or absent for a run not reached by a reopen, and
   * for every closed run. The fold sets it; for the server's state the local view derives it
   * from the events ({@link openReopen} in `fold.ts`).
   */
  reopen_id?: string | null;
  /**
   * Not on the wire: the id (lowercase) of the event that opened the open segment, a next or
   * a lap; null for segment 0 (the run's start) and while the run isn't open. Absent when not
   * known. The move-proof key of a fired alert (lap-move.md §3.6): a move retimes the segment
   * but never changes its opener. The fold sets it; for the server's state the local view
   * derives it from the events ({@link openOpener} in `fold.ts`).
   */
  open_event_id?: string | null;
}
export interface RunStateWire {
  status: RunStatus;
  started_at: string;
  ended_at: string | null;
  open: OpenSegmentWire | null;
  next_step: string | null;
  paused_since: string | null;
  segments: SegmentWire[];
  skipped: string[];
  pauses: PauseWire[];
  effects: Record<string, Effect>;
  terminal_id: string | null;
  next_lap_type: string | null;
  lap_count: number;
  marks: MarkWire[];
  last_activity_at: string | null;
}

/** `entries.timing` (§2.3). `terminal_id` is the applied stop (an edit keeps it). */
export interface Timing {
  started_at: number;
  ended_at: number;
  active_ms: number;
  paused_ms: number;
  complete: boolean;
  edited: boolean;
  readonly segments: readonly Segment[];
  readonly skipped: readonly string[];
  readonly pauses: readonly Pause[];
  terminal_id: string | null;
  /** By instant then id (run-epic.md §1.3); none on a pre-v6 stored timing. */
  readonly marks: readonly Mark[];
  /** The terminal stop is an automatic end (run-epic.md §1.6). */
  auto_ended: boolean;
}
export interface TimingWire extends Omit<
  Timing,
  'started_at' | 'ended_at' | 'segments' | 'pauses' | 'marks'
> {
  started_at: string;
  ended_at: string;
  segments: SegmentWire[];
  pauses: PauseWire[];
  marks: MarkWire[];
}

/**
 * A stored `entries.timing` as clients decode it: a pre-v2 timing has no `terminal_id`,
 * `lap_type`, `event_id`, `opened_by` or pause `id`, and they read null (timers2.md §3.3); a
 * pre-v6 one has no `excluded`, `marks` or `auto_ended`: false, none and false (run-epic.md
 * §1.1).
 */
export type StoredSegmentWire = Omit<
  SegmentWire,
  'lap_type' | 'event_id' | 'opened_by' | 'excluded'
> &
  Partial<Pick<SegmentWire, 'lap_type' | 'event_id' | 'opened_by' | 'excluded'>>;
export type StoredPauseWire = Omit<PauseWire, 'id' | 'start_id' | 'end_id'> &
  Partial<Pick<PauseWire, 'id' | 'start_id' | 'end_id'>>;
export interface StoredTimingWire extends Omit<
  TimingWire,
  'segments' | 'pauses' | 'terminal_id' | 'marks' | 'auto_ended'
> {
  segments: StoredSegmentWire[];
  pauses: StoredPauseWire[];
  terminal_id?: string | null;
  marks?: MarkWire[];
  auto_ended?: boolean;
}

/** `getTopicTiming`'s answer (§9.2), in integer milliseconds. */
export interface Summary {
  best_ms: number | null;
  median_ms: number | null;
  mean_ms: number | null;
}
export interface StepStats extends Summary {
  key: string;
  label: string;
  current: boolean;
  done: number;
  skipped: number;
}
/** One lap-type key seen in range (timers2.md §7.4). */
export interface LapTypeStats extends Summary {
  key: string;
  label: string;
  /** Its lap segments over every timed run. */
  laps: number;
  /** run-epic.md §1.7: the current version's target and the runs that met theirs. The stats
   * stream fills them in; until then null and 0, as the server sends them. */
  target_ms: number | null;
  runs_met: number;
}
export interface LapStats {
  runs_with_laps: number;
  median_ms: number | null;
  mean_ms: number | null;
}
export interface PausedStats {
  runs_with_pauses: number;
  median_ms: number | null;
}
export interface SeriesPoint {
  entry_id: string;
  captured_at: number;
  started_at: number;
  active_ms: number;
  paused_ms: number;
  complete: boolean;
  steps: Record<string, number>;
  /** `active_ms` per lap type in that run; untyped laps are left out. */
  lap_types: Record<string, number>;
  /** run-epic.md §1.4, §1.6: `counted_ms` is the active time less the excluded segments';
   * `excluded` and `cycles` are the stats stream's to fill in (false and 0 until then). */
  excluded: boolean;
  counted_ms: number;
  cycles: number;
}
export interface SeriesPointWire extends Omit<SeriesPoint, 'captured_at' | 'started_at'> {
  captured_at: string;
  started_at: string;
}
export interface TopicTiming {
  runs: number;
  /** How many of `runs` are bad data (run-epic.md §1.4); 0 until the stats stream fills it in. */
  excluded_runs: number;
  complete_runs: number;
  total: Summary;
  steps: StepStats[];
  lap_types: LapTypeStats[];
  laps: LapStats;
  paused: PausedStats;
  series: SeriesPoint[];
}
export interface TopicTimingWire extends Omit<TopicTiming, 'series'> {
  series: SeriesPointWire[];
}
