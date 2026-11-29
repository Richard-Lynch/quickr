/**
 * Run alerts in the PWA (timers2.md §9.2): the pure planner. The maths is iOS's
 * `RunAlertPlan` (§9.1): for the **open segment** only, each alert of its step or lap type
 * fires at `seg_started_at + paused_in_segment_so_far + at_ms`, on the server's clock; none
 * while paused (`paused_since` set) or once the run is closed, none for an alert the
 * server hasn't evaluated (`at_ms` missing), and none at the segment's start (`at_ms <= 0`).
 *
 * The PWA fires only while the page is open: a background tab's timers are frozen or late,
 * so `RunAlerts.tsx` recomputes on return and fires what is at most {@link LATE_DROP_MS}
 * late; an older one is dropped (a missed alert, not a late one).
 *
 * A fired alert is remembered by `(run, opener event id, alert key)` (lap-move.md §3.6), not
 * by the segment's start: a move retimes the open segment but keeps its opener, so moving its
 * start later can't fire an alert again, and a move earlier records the alerts now at or
 * before the confirm instant as fired ({@link pastAlerts}).
 */
import type { LapType, RunState, TimerAlert, TimerStep } from './types';

/** An alert later than this when the page can fire it is dropped (§9.2). */
export const LATE_DROP_MS = 30_000;

/** What the planner reads of a timer: its steps' and lap types' alerts. */
export interface AlertTimer {
  readonly steps: readonly TimerStep[];
  readonly laps?: readonly LapType[];
}

/** What the planner reads of a run (a `LocalRun` is one). */
export interface AlertRun {
  id: string;
  /** Other ids of the run (a merged run's), so an alert fired under one isn't refired. */
  aliases?: readonly string[] | undefined;
  state: Pick<RunState, 'open' | 'paused_since' | 'pauses' | 'open_event_id'>;
}

export interface PlannedAlert {
  /** `{run_id}.{seg}.{alert.key}` (lowercase run id), as iOS's identifier after its prefix. */
  id: string;
  run_id: string;
  seg: number;
  key: string;
  /** The alert's label. */
  label: string;
  /** The open segment's label ("Rest 1"). */
  segment: string;
  /** When it fires, epoch ms on the server's clock. */
  at: number;
  /** The open segment's start. */
  seg_started_at: number;
  /**
   * What the open segment is known by in the fired record ({@link alertKeys}): its opener's
   * event id, `start` for segment 0 (lap-move.md §3.6). A move keeps it (no re-fire); a removed
   * lap reopens an earlier segment, another opener (re-armed). `seg{index}@{start}` when the
   * opener isn't known here.
   */
  opener: string;
  /** The run's other ids (aliases), for {@link alertKeys}. */
  aliases: readonly string[];
}

/** The alerts of the open segment's step or lap type (an untyped lap has none). */
function segmentAlerts(
  timer: AlertTimer,
  open: NonNullable<RunState['open']>,
): readonly TimerAlert[] {
  if (open.kind === 'step') {
    return timer.steps.find((s) => s.key === open.step)?.alerts ?? [];
  }
  if (open.lap_type === null) return [];
  return timer.laps?.find((l) => l.key === open.lap_type)?.alerts ?? [];
}

/**
 * Every alert of the open segment with its instant, earliest first, then in the timer's
 * order: `seg_started_at + paused_in_segment_so_far + at_ms` (§9.1), with the pauses counted
 * up to `now`. None while paused or once closed, none with `at_ms` missing or `<= 0`.
 */
function segmentPlan(
  run: AlertRun,
  timer: AlertTimer | null | undefined,
  now: number,
): PlannedAlert[] {
  const { open, paused_since, pauses } = run.state;
  if (!timer || !open || paused_since !== null) return [];
  // The segment's closed pauses so far: none can start after now, so this is stable.
  const to = Math.max(now, open.started_at);
  const paused = pauses.reduce(
    (sum, p) => sum + Math.max(0, Math.min(p.end, to) - Math.max(p.start, open.started_at)),
    0,
  );
  const runId = run.id.toLowerCase();
  const aliases = (run.aliases ?? []).map((a) => a.toLowerCase());
  const known = run.state.open_event_id;
  const opener =
    open.index === 0
      ? 'start'
      : known != null
        ? known.toLowerCase()
        : `seg${String(open.index)}@${String(open.started_at)}`;
  return segmentAlerts(timer, open)
    .flatMap((alert, index) => {
      // An alert at the segment's start (`at_ms` 0, e.g. `0s` or `t-t`) never fires, as iOS
      // never schedules it (only future instants): the clients agree (M1 review P3-8).
      if (alert.at_ms === undefined || alert.at_ms <= 0) return [];
      return [{ alert, index, at: open.started_at + paused + alert.at_ms }];
    })
    .sort((a, b) => a.at - b.at || a.index - b.index)
    .map(({ alert, at }) => ({
      id: `${runId}.${String(open.index)}.${alert.key}`,
      run_id: runId,
      seg: open.index,
      key: alert.key,
      label: alert.label,
      segment: open.label,
      at,
      seg_started_at: open.started_at,
      opener,
      aliases,
    }));
}

/**
 * The open segment's alerts whose instant is after `now − graceMs` (`now` on the server's
 * clock), earliest first, then in the timer's order. With the default grace 0, only future
 * ones, as iOS plans them.
 */
export function planAlerts(
  run: AlertRun,
  timer: AlertTimer | null | undefined,
  now: number,
  graceMs = 0,
): PlannedAlert[] {
  return segmentPlan(run, timer, now).filter((a) => a.at > now - graceMs);
}

/**
 * The open segment's alerts whose instant is at or before `until` (lap-move.md §2.4, "Alerts
 * [pwa]"): after a backdated Lap or Next, the new segment's alerts that are already past, to
 * record as fired before the state renders, so the 30 s catch-up doesn't fire them late. An
 * open pause counts as ending at `until`, so an alert past in active time stays past after
 * the resume (its key doesn't depend on its instant).
 */
export function pastAlerts(
  run: AlertRun,
  timer: AlertTimer | null | undefined,
  until: number,
): PlannedAlert[] {
  const { paused_since: since, pauses } = run.state;
  const state =
    since === null
      ? run.state
      : {
          ...run.state,
          paused_since: null,
          pauses: [
            ...pauses,
            { start: since, end: Math.max(since, until), id: null, start_id: null, end_id: null },
          ],
        };
  return segmentPlan({ ...run, state }, timer, until).filter((a) => a.at <= until);
}

/**
 * `alert_floor` for Pause earlier… (lap-move.md §2.2, §2.4): the latest instant at or before
 * `now` of the open segment's alerts, as {@link planAlerts} computes them, or null when there
 * is none. A backdated pause can't go back past an alert that has fired.
 */
export function alertFloor(
  run: AlertRun,
  timer: AlertTimer | null | undefined,
  now: number,
): number | null {
  const past = segmentPlan(run, timer, now).filter((a) => a.at <= now);
  return past.length ? Math.max(...past.map((a) => a.at)) : null;
}

/** The run's next alert after `now` (server clock), or null (§9.2 `nextAlert`). */
export function nextAlert(
  run: AlertRun,
  timer: AlertTimer | null | undefined,
  now: number,
): PlannedAlert | null {
  return planAlerts(run, timer, now)[0] ?? null;
}

/**
 * The keys an alert is remembered by once fired: `{run}.{opener}.{alert key}`, one per id of
 * its run (aliases too). The opener, not the segment's start (lap-move.md §3.6): move-proof.
 */
export function alertKeys(alert: PlannedAlert): string[] {
  return [alert.run_id, ...alert.aliases].map((id) => `${id}.${alert.opener}.${alert.key}`);
}

export interface AlertSchedule {
  /** To fire now: instants in `(now − LATE_DROP_MS, now]` not fired yet, earliest first. */
  due: PlannedAlert[];
  /** The earliest unfired alert after `now`, over every run: the one timeout's target. */
  next: PlannedAlert | null;
}

/**
 * What to fire now and what to wait for, over every run. `fired` holds {@link alertKeys}
 * of the alerts fired already. An alert exactly {@link LATE_DROP_MS} late still fires.
 */
export function alertSchedule(
  sources: readonly { run: AlertRun; timer: AlertTimer | null | undefined }[],
  now: number,
  fired: ReadonlySet<string>,
): AlertSchedule {
  const due: PlannedAlert[] = [];
  let next: PlannedAlert | null = null;
  for (const { run, timer } of sources) {
    for (const alert of planAlerts(run, timer, now, LATE_DROP_MS + 1)) {
      if (alertKeys(alert).some((k) => fired.has(k))) continue;
      if (alert.at <= now) due.push(alert);
      else if (next === null || alert.at < next.at) next = alert;
    }
  }
  due.sort((a, b) => a.at - b.at);
  return { due, next };
}
