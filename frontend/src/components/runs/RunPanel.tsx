/**
 * The run panel on a timed topic's Record page (active-surfaces.md §6.1, as the iOS run screen
 * of §2.1): the header (badge, total clock, headline with the segment clock, alert line), then
 * `RunControls` (the primary, Stop and Pause or Resume, a "More" sheet with Skip and Discard
 * run…), then the step and lap table. Idle, it offers Start.
 *
 * "Lap earlier…", "Next earlier…" and "Pause earlier…" (lap-move.md §2, §4.2): from the More
 * sheet or a long press, the adjust-time sheet over the backdate range of the local view,
 * frozen when it opens; Confirm re-checks and sends the backdated tap (`useRunActions.tap`
 * with `at`).
 *
 * Moving a live boundary (lap-move.md §4.2, D5, amending D-3's "no buttons"): the table's
 * closed rows (done steps, laps and pauses) and the open segment's row are navigation, with
 * a chevron: a tap opens the boundary sheet ("Rest 2 started at 14:02:31"), with Move… (the
 * adjust-time sheet over that boundary's window, from the local view's fold v5) and, for a
 * lap or a pause, Remove… (the entry detail's confirm, now live). The open segment's row
 * moves its start ("Started late? Move the start of Rest 2"); a pause row offers its start
 * and its end, each when movable. A boundary that can't be moved (the run's start, a gap's
 * edges) shows no Move, and a row with nothing to offer isn't a button.
 */
import { useEffect, useMemo, useRef, useState } from 'react';

import { topicStyle, type Appearance } from '../../lib/appearance';
import type { RunEventPayload } from '../../lib/outbox/kinds';
import type { OutboxItem } from '../../lib/outbox/types';
import {
  backdateWindow,
  BackdateRefused,
  MoveRefused,
  type RunContext,
} from '../../lib/runs/actions';
import { candidate, type BackdateKind } from '../../lib/runs/backdate';
import { fold, type MoveTarget } from '../../lib/runs/fold';
import { fmtDuration } from '../../lib/runs/format';
import { parseInstant } from '../../lib/runs/instant';
import { isOpen, openPauseId, type LocalRun } from '../../lib/runs/localView';
import type { Timer, TimerStep } from '../../lib/runs/types';
import { StickyActions } from '../AppShell';
import { Button } from '../ui/Button';
import { Badge, Card } from '../ui/Card';
import { cn } from '../ui/cn';
import { Icon } from '../ui/Icon';
import { ConfirmSheet } from '../ui/Sheet';
import {
  agoLabel,
  AdjustTimeSheet,
  clockTime,
  moveLabel,
  type AdjustOutcome,
  type AdjustRange,
} from './AdjustTimeSheet';
import { ChoiceSheet, type Choice } from './ChoiceSheet';
import { runTimer } from './context';
import { clockClass, Duration, useServerNow } from './RunClock';
import type { ReopenOffer } from './reopen';
import { actionLabel, backdateTitle, RunControls, type BackdateItem } from './RunControls';
import {
  actions as runActions,
  activeMs,
  alertLine,
  checklist,
  expectOf,
  headline,
  segmentMs,
  type ChecklistRow,
  type RunAction,
} from './model';
import { movePreview } from './movePreview';
import { liveMoveModel, type MoveModel } from './useMoves';
import { useRunCooldown, type RunActions } from './useRunActions';

export function RunPanel({
  run,
  ctx,
  timer: pinned,
  topic,
  actions,
  onStopped,
  onDiscarded,
  onReverted,
  appearance = null,
}: {
  run: LocalRun;
  /** The run's own version's context; null while it isn't known (controls wait). */
  ctx: RunContext | null;
  /**
   * The run's pinned version's timer, when its versions are known (lap types and alerts read
   * it); otherwise one is made from the steps the run knows, or none when those are unknown.
   */
  timer?: Timer | null | undefined;
  /** The topic's name, for the controls' accessible names. */
  topic: string;
  /** The topic's colours (appearance.md §6.4): the hero primary and the Running dot. */
  appearance?: Appearance | null | undefined;
  actions: RunActions;
  /** The stop is queued. `totalMs` is the run's active time at the tap. */
  onStopped: (run: LocalRun, item: OutboxItem<RunEventPayload>, totalMs: number) => void;
  onDiscarded: () => void;
  /** Undo resume…: the discard of a reopened run, queued; the stop and its entry stay. */
  onReverted: () => void;
}) {
  const paused = run.status === 'paused';
  const tinted = Boolean(appearance?.color);
  const now = useServerNow(!paused);
  // Null: the steps aren't known here yet (no step list, no Skip; the clock still runs).
  const steps: readonly TimerStep[] | null = ctx ? ctx.steps : run.steps;
  const timer = runTimer(pinned, steps);
  const total = activeMs(run.state, now);
  const segment = segmentMs(run.state, now);
  const open = run.state.open;
  const head = headline(run.state, run.status, timer);
  const alert = alertLine(run.state, timer, now);
  // A reopen queued from the entry, not acked yet (§1.2 row 11, timers2.md §5.3): the header
  // says "Resuming…" and there are no controls until the server answers.
  const resuming = run.resuming;
  // A reopened run's destructive action is `revert` ("Undo resume…", row 10), from M1's model.
  const list = resuming ? [] : runActions(run.state, run.status, timer, now);
  const [confirmDiscard, setConfirmDiscard] = useState(false);
  const [confirmRevert, setConfirmRevert] = useState(false);
  const cooling = useRunCooldown(run.topic_id);

  // "…earlier" (lap-move.md §4.2): Lap or Next as the primary is, and Pause while running.
  // Offered when the range can be computed here (the steps are known); enabled when it isn't
  // empty.
  const primaryKind = list.find((a) => a.role === 'primary')?.kind.type;
  const backdate = useMemo((): BackdateItem[] => {
    if (!ctx || resuming) return [];
    const kinds: BackdateKind[] = [];
    if (primaryKind === 'lap' || primaryKind === 'next') kinds.push(primaryKind);
    if (run.status === 'running') kinds.push('pause');
    return kinds.flatMap((kind) => {
      const w = backdateWindow(run, ctx, kind);
      return w ? [{ kind, enabled: w.range !== null }] : [];
    });
    // `now` re-reads the ranges as time passes.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [run, ctx, resuming, primaryKind, now]);
  const [adjust, setAdjust] = useState<{
    kind: BackdateKind;
    anchor: number;
    range: AdjustRange;
  } | null>(null);
  // The latest view, for the re-check's recomputed range (the confirm's closure is older).
  const latest = useRef(run);
  useEffect(() => {
    latest.current = run;
  }, [run]);
  // The run closed under the sheet (stopped elsewhere, say): the sheet closes for good, and the
  // panel says why. Not reopened by a later reopen of the same run.
  if (adjust !== null && !isOpen(run)) setAdjust(null);
  const openAdjust = (kind: BackdateKind) => {
    if (!ctx) return;
    const w = backdateWindow(run, ctx, kind);
    if (w?.range) setAdjust({ kind, anchor: w.now, range: w.range });
  };
  const confirmAdjust = async (kind: BackdateKind, t: number): Promise<AdjustOutcome> => {
    if (!ctx) return { kind: 'closed' };
    try {
      const item = await actions.tap(run.id, ctx, kind, {}, undefined, { at: t });
      return { kind: item ? 'done' : 'closed' };
    } catch (err) {
      // `tap` rejects only with BackdateRefused: pick again in the recomputed range.
      if (!(err instanceof BackdateRefused) || !isOpen(latest.current)) return { kind: 'closed' };
      return { kind: 'changed', range: backdateWindow(latest.current, ctx, kind)?.range ?? null };
    }
  };

  // Moving a live boundary (lap-move.md §4.2): the row tapped, then its Move or Remove.
  // `now` re-reads the windows' ends (capped at now) as time passes.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const move = useMemo(() => liveMoveModel(run, ctx, actions.move), [run, ctx, actions, now]);
  const [boundary, setBoundary] = useState<Boundary | null>(null);
  const [moving, setMoving] = useState<{
    title: string;
    target: MoveTarget;
    now: number;
  } | null>(null);
  const [removing, setRemoving] = useState<Boundary['remove']>(null);
  const [removeBusy, setRemoveBusy] = useState(false);
  // The sheets belong to the run they were opened on: they close when it closes, or when the
  // panel shows another run (its targets are another run's events).
  const [sheetsRun, setSheetsRun] = useState(run.id);
  if (sheetsRun !== run.id) setSheetsRun(run.id);
  if (
    (boundary !== null || moving !== null || removing !== null) &&
    (!isOpen(run) || sheetsRun !== run.id)
  ) {
    setBoundary(null);
    setMoving(null);
    setRemoving(null);
  }
  const pickBoundary = (b: Boundary, id: string) => {
    setBoundary(null);
    if (id === 'remove') {
      setRemoving(b.remove);
      return;
    }
    const m = b.moves.find((x) => x.id === id);
    // Read the window now: the row may have changed since it was drawn.
    const target = m ? move?.targetOf(m.target) : null;
    if (m && target) setMoving({ title: m.title, target, now });
  };
  const confirmMove = async (target: string, t: number): Promise<AdjustOutcome> => {
    if (!move) return { kind: 'closed' };
    try {
      const item = await move.move(target, t);
      return { kind: item ? 'done' : 'closed' };
    } catch (err) {
      if (!(err instanceof MoveRefused) || !isOpen(latest.current)) return { kind: 'closed' };
      const w = err.window;
      return { kind: 'changed', range: w && w.min <= w.max ? { lo: w.min, hi: w.max } : null };
    }
  };
  const confirmRemove = async (target: string) => {
    if (!ctx) return;
    setRemoveBusy(true);
    try {
      await actions.tap(run.id, ctx, 'remove', {}, undefined, { target });
    } finally {
      setRemoveBusy(false);
      setRemoving(null);
    }
  };

  // Captured at render: a second tap before the screen catches up targets what it saw.
  const expect = expectOf(run, steps);
  const tap = (type: Parameters<RunActions['tap']>[2]) =>
    ctx ? actions.tap(run.id, ctx, type, {}, expect) : Promise.resolve(null);
  const stop = async () => {
    const item = await tap('stop');
    if (item) onStopped(run, item, activeMs(run.state, parseInstant(item.payload.event.at)));
  };
  const onAction = (a: RunAction) => {
    switch (a.kind.type) {
      case 'next':
      case 'lap':
      case 'skip':
      case 'pause':
      case 'resume':
        void tap(a.kind.type);
        return;
      case 'stop':
        void stop();
        return;
      case 'discard':
        setConfirmDiscard(true);
        return;
      case 'revert':
        setConfirmRevert(true);
        return;
      // Not an open run's (§1.2 rows 2, 12, 13).
      case 'start':
      case 'addDetails':
      case 'reopen':
        return;
    }
  };

  return (
    <>
      <Card
        className="flex flex-col gap-5 p-5 sm:p-6"
        aria-label="Run"
        style={topicStyle(appearance)}
      >
        <div className="flex items-center justify-between gap-3">
          <Badge tone={paused ? 'warn' : 'accent'}>
            {paused ? (
              <Icon name="pause" className="size-3.5" strokeWidth={2.6} />
            ) : (
              <span className="relative flex size-2">
                <span
                  className={cn(
                    'absolute inline-flex size-full animate-ping rounded-full opacity-60 motion-reduce:hidden',
                    tinted ? 'bg-topic-tint' : 'bg-accent',
                  )}
                />
                <span
                  data-testid="run-dot"
                  className={cn(
                    'relative inline-flex size-2 rounded-full',
                    tinted ? 'bg-topic-tint' : 'bg-accent',
                  )}
                />
              </span>
            )}
            {resuming ? 'Resuming…' : paused ? 'Paused' : 'Running'}
          </Badge>
          {run.queued.length > 0 ? (
            <span className="text-xs text-muted">Saved on this device</span>
          ) : null}
        </div>

        <div className="@container flex flex-col items-center gap-2 text-center">
          <Duration
            ms={total}
            label="Total"
            className={cn(clockClass('total', total), paused && 'text-muted')}
            testId="run-clock-total"
          />
          {open ? (
            <p className="flex flex-wrap items-baseline justify-center gap-x-3 gap-y-1">
              <span className="text-lg font-semibold text-ink-soft" data-testid="segment-label">
                {head.text}
              </span>
              <Duration
                ms={segment}
                className={cn(clockClass('segment', total), paused && 'text-muted')}
                testId="run-clock-segment"
              />
            </p>
          ) : null}
          {alert !== null ? (
            <p className="flex items-center gap-1.5 text-sm text-ink-soft" data-testid="alert-line">
              <Icon name="bell" className="size-3.5" />
              {alert}
            </p>
          ) : null}
        </div>

        <RunControls
          actions={list}
          busy={ctx === null || actions.busy || cooling}
          topic={topic}
          onAction={onAction}
          tinted={tinted}
          backdate={backdate}
          onBackdate={openAdjust}
        />

        <Steps
          run={run}
          steps={steps}
          segmentMs={segment}
          now={now}
          move={move}
          canRemove={ctx !== null && !resuming}
          onOpen={setBoundary}
        />
      </Card>

      {adjust && ctx ? (
        <AdjustTimeSheet
          open
          title={backdateTitle(adjust.kind)}
          subtitle={backdateSubtitle(adjust.kind, run, ctx, adjust.range.hi)}
          anchor={adjust.anchor}
          range={adjust.range}
          preview={(t) => backdatePreview(adjust.kind, run, ctx, t, adjust.anchor)}
          confirmLabel={(t) =>
            agoLabel(
              adjust.kind === 'pause' ? 'Pause' : adjust.kind === 'lap' ? 'Lap' : 'Next',
              adjust.anchor - t,
            )
          }
          onConfirm={async (t) => {
            const out = await confirmAdjust(adjust.kind, t);
            if (out.kind !== 'changed') setAdjust(null);
            return out;
          }}
          onCancel={() => setAdjust(null)}
        />
      ) : null}
      <ChoiceSheet
        open={boundary !== null}
        title={boundary?.title ?? ''}
        description={boundary?.description}
        label="Boundary actions"
        choices={boundary ? boundaryChoices(boundary) : []}
        onPick={(id) => {
          if (boundary) pickBoundary(boundary, id);
        }}
        onClose={() => setBoundary(null)}
      />
      {moving && ctx ? (
        <AdjustTimeSheet
          open
          mode="move"
          title={moving.title}
          subtitle={`Currently ${clockTime(moving.target.at)}`}
          anchor={moving.target.at}
          range={{ lo: moving.target.min, hi: moving.target.max }}
          preview={(t) =>
            movePreview(
              run.id,
              { steps: ctx.steps ?? [], laps: ctx.laps ?? [] },
              run.events,
              moving.target,
              t,
              moving.now,
            )
          }
          confirmLabel={moveLabel}
          onConfirm={async (t) => {
            const out = await confirmMove(moving.target.target, t);
            if (out.kind !== 'changed') setMoving(null);
            return out;
          }}
          onCancel={() => setMoving(null)}
        />
      ) : null}
      <ConfirmSheet
        open={removing !== null}
        onClose={() => setRemoving(null)}
        onConfirm={() => {
          if (removing) void confirmRemove(removing.target);
        }}
        title={removing?.pause ? 'Remove this pause?' : 'Remove this lap?'}
        body={
          <p>
            {removing?.pause ? 'Its time becomes active.' : 'Its time joins the previous segment.'}
          </p>
        }
        confirmLabel="Remove"
        danger
        busy={removeBusy}
      />
      <ConfirmSheet
        open={confirmDiscard}
        onClose={() => setConfirmDiscard(false)}
        onConfirm={() => {
          void tap('discard').then((item) => {
            setConfirmDiscard(false);
            if (item) onDiscarded();
          });
        }}
        title="Discard this run?"
        body="Its times won’t be saved. This can’t be undone."
        confirmLabel="Discard"
        cancelLabel="Keep timing"
        danger
        busy={actions.busy}
      />
      {/* A revert is the run's discard after its reopen (timers2.md §3.4): the server restores
          the stop, and the outbox doesn't drop the queue for it (K6, §5.5). */}
      <ConfirmSheet
        open={confirmRevert}
        onClose={() => setConfirmRevert(false)}
        onConfirm={() => {
          void tap('discard').then((item) => {
            setConfirmRevert(false);
            if (item) onReverted();
          });
        }}
        title="Undo the resume?"
        body="The run goes back to how it was when you stopped it, and its entry stays saved."
        confirmLabel="Undo resume"
        cancelLabel="Keep timing"
        danger
        busy={actions.busy}
      />
    </>
  );
}

const STATUS_ICON: Record<ChecklistRow['status'], React.ReactNode> = {
  done: <Icon name="check" className="size-3.5" strokeWidth={3} />,
  skipped: <Icon name="skip" className="size-3" strokeWidth={2.4} />,
  current: <span className="size-2 rounded-full bg-on-accent" />,
  upcoming: null,
};

/**
 * What a row's boundary sheet offers (lap-move.md §4.2): its Moves (each a target event id,
 * looked up in the run's windows when picked) and its Remove; null rows have neither.
 */
interface Boundary {
  title: string;
  description?: string;
  moves: { id: string; label: string; title: string; target: string; testId: string }[];
  remove: { target: string; pause: boolean } | null;
}

function boundaryChoices(b: Boundary): Choice[] {
  const moves = b.moves.map((m): Choice => ({
    id: m.id,
    testId: m.testId,
    label: m.label,
    icon: 'clock',
  }));
  return b.remove
    ? [
        ...moves,
        {
          id: 'remove',
          testId: 'run-boundary-remove',
          label: b.remove.pause ? 'Remove this pause…' : 'Remove this lap…',
          icon: 'x',
          danger: true,
        },
      ]
    : moves;
}

interface TableRow {
  key: string;
  status: ChecklistRow['status'];
  label: string;
  ms: number | null;
  lap?: boolean;
  pause?: boolean;
  /** The segment it times (0-based in the run), or null (a skipped or upcoming step). */
  seg: number | null;
  testId?: string;
  boundary: Boundary | null;
}

/**
 * The boundary sheet of segment `k`'s row: Move its start (when that boundary is movable:
 * never segment 0's) and, for a closed lap opened by a lap tap, Remove.
 */
function segmentBoundary(
  run: LocalRun,
  k: number,
  move: MoveModel | null,
  canRemove: boolean,
): Boundary | null {
  const { segments, open } = run.state;
  const closed = segments[k];
  const isOpenSeg = !closed && open?.index === k;
  if (!closed && !isOpenSeg) return null;
  const label = closed ? closed.label : (open?.label ?? '');
  const startedAt = closed ? closed.started_at : (open?.started_at ?? 0);
  const opener = closed ? closed.event_id : (run.state.open_event_id ?? null);
  const target =
    move?.targetOf(opener) ??
    move?.targets.find((t) => t.kind === 'boundary' && t.index === k) ??
    null;
  const moves: Boundary['moves'] = target
    ? [
        {
          id: 'move',
          label: isOpenSeg ? `Move the start of ${label}…` : 'Move…',
          title: `Move the start of ${label}`,
          target: target.target,
          testId: 'run-boundary-move',
        },
      ]
    : [];
  const remove =
    canRemove && closed?.kind === 'lap' && closed.opened_by === 'lap' && closed.event_id !== null
      ? { target: closed.event_id, pause: false }
      : null;
  if (moves.length === 0 && remove === null) return null;
  return {
    title: `${label} started at ${clockTime(startedAt)}`,
    ...(isOpenSeg ? { description: `Started late? Move the start of ${label}.` } : {}),
    moves,
    remove,
  };
}

/** A pause row's pause: closed, or the open one (`end` null, `j` −1). */
interface PauseRow {
  start: number;
  end: number | null;
  id: string | null;
  start_id: string | null;
  end_id: string | null;
  /** Its index in `state.pauses`; −1 for the open pause. */
  j: number;
}

/** The boundary sheet of a pause row: Move its start and its end (each when movable), Remove. */
function pauseBoundary(
  pause: PauseRow,
  move: MoveModel | null,
  canRemove: boolean,
): Boundary | null {
  const start = move?.targetOf(pause.start_id) ?? null;
  const end = pause.end === null ? null : (move?.targetOf(pause.end_id) ?? null);
  const moves: Boundary['moves'] = [];
  if (start?.kind === 'pause_start')
    moves.push({
      id: 'start',
      label: 'Move the pause’s start…',
      title: 'Move the pause’s start',
      target: start.target,
      testId: 'run-boundary-move-start',
    });
  if (end?.kind === 'pause_end')
    moves.push({
      id: 'end',
      label: 'Move the pause’s end…',
      title: 'Move the pause’s end',
      target: end.target,
      testId: 'run-boundary-move-end',
    });
  const remove =
    canRemove && pause.end !== null && pause.id !== null ? { target: pause.id, pause: true } : null;
  if (moves.length === 0 && remove === null) return null;
  return {
    title:
      pause.end === null
        ? `Paused since ${clockTime(pause.start)}`
        : `Paused ${clockTime(pause.start)}–${clockTime(pause.end)}`,
    moves,
    remove,
  };
}

/**
 * The table's rows: the step checklist (§11.2), then the laps, with the pauses (closed, and
 * the open one) after the row of the segment they start in.
 */
function tableRows(
  run: LocalRun,
  steps: readonly TimerStep[] | null,
  live: number,
  now: number,
  move: MoveModel | null,
  canRemove: boolean,
): TableRow[] {
  const { state } = run;
  const open = state.open;
  const seg = (k: number): Pick<TableRow, 'seg' | 'testId' | 'boundary'> => ({
    seg: k,
    testId: `run-row-${String(k)}`,
    boundary: segmentBoundary(run, k, move, canRemove),
  });
  const rows: TableRow[] = checklist(state, steps).map((r) => {
    const k =
      r.status === 'done'
        ? state.segments.findIndex((x) => x.kind === 'step' && x.step === r.key)
        : r.status === 'current' && open
          ? open.index
          : -1;
    return {
      key: r.key,
      status: r.status,
      label: r.label,
      ms: r.status === 'current' ? live : r.ms,
      ...(k >= 0 ? seg(k) : { seg: null, boundary: null }),
    };
  });
  state.segments.forEach((x, k) => {
    if (x.kind === 'lap')
      rows.push({
        key: `lap-${String(k)}`,
        status: 'done',
        label: x.label,
        ms: x.active_ms,
        lap: true,
        ...seg(k),
      });
  });
  if (open?.kind === 'lap')
    rows.push({
      key: 'lap-open',
      status: 'current',
      label: open.label,
      ms: live,
      lap: true,
      ...seg(open.index),
    });

  // Segment k's start, for placing the pauses.
  const starts = [...state.segments.map((x) => x.started_at), ...(open ? [open.started_at] : [])];
  const segOf = (t: number) => {
    let k = -1;
    starts.forEach((s, i) => {
      if (s <= t) k = i;
    });
    return k;
  };
  const openPause = openPauseId(run);
  const pauses: PauseRow[] = [
    ...state.pauses.map((p, j): PauseRow => ({ ...p, j })),
    ...(state.paused_since !== null
      ? [
          {
            start: state.paused_since,
            end: null,
            id: openPause,
            start_id: openPause,
            end_id: null,
            j: -1,
          },
        ]
      : []),
  ].sort((a, b) => a.start - b.start);
  // Insert from the last, so earlier insert points stay put.
  for (const p of [...pauses].reverse()) {
    const k = segOf(p.start);
    // The row of the segment it starts in, else of the latest segment before it shown here
    // (by segment index: the checklist's step rows come before the lap rows, whatever the
    // order the segments ran in).
    let at = -1;
    let best = -1;
    rows.forEach((r, i) => {
      if (r.seg !== null && r.seg <= k && r.seg >= best) {
        best = r.seg;
        at = i;
      }
    });
    // Right after that row (the later pauses are already there, after it).
    rows.splice(at + 1, 0, {
      key: `pause-${String(p.j)}`,
      status: p.end === null ? 'current' : 'done',
      label: 'Paused',
      ms: (p.end ?? now) - p.start,
      pause: true,
      seg: null,
      testId: p.j < 0 ? 'run-pause-row-open' : `run-pause-row-${String(p.j)}`,
      boundary: pauseBoundary(p, move, canRemove),
    });
  }
  return rows;
}

/** The step checklist (§11.2), then the laps, with the pauses between them. */
function Steps({
  run,
  steps,
  segmentMs: live,
  now,
  move,
  canRemove,
  onOpen,
}: {
  run: LocalRun;
  steps: readonly TimerStep[] | null;
  segmentMs: number;
  now: number;
  move: MoveModel | null;
  canRemove: boolean;
  onOpen: (b: Boundary) => void;
}) {
  const rows = tableRows(run, steps, live, now, move, canRemove);
  if (rows.length === 0) return null;
  // Rows that aren't buttons keep the chevron's column, so the times line up.
  const tappable = rows.some((r) => r.boundary !== null);
  return (
    <ol
      aria-label="Steps"
      className="flex flex-col divide-y divide-dashed divide-line overflow-hidden rounded-2xl border border-line"
    >
      {rows.map((r) => (
        <Row
          key={r.key}
          status={r.status}
          label={r.label}
          ms={r.ms}
          lap={r.lap}
          pause={r.pause}
          testId={r.testId}
          chevronColumn={tappable}
          onOpen={r.boundary ? () => r.boundary && onOpen(r.boundary) : undefined}
        />
      ))}
    </ol>
  );
}

function Row({
  status,
  label,
  ms,
  lap = false,
  pause = false,
  testId,
  chevronColumn = false,
  onOpen,
}: {
  status: ChecklistRow['status'];
  label: string;
  ms: number | null;
  lap?: boolean | undefined;
  pause?: boolean | undefined;
  testId?: string | undefined;
  /** Some row of the table has a chevron: this one keeps its column. */
  chevronColumn?: boolean | undefined;
  /** The row opens its boundary sheet (lap-move.md §4.2): a button with a chevron. */
  onOpen?: (() => void) | undefined;
}) {
  const body = (
    <>
      {pause ? (
        <span aria-hidden className="grid size-5.5 shrink-0 place-items-center text-muted">
          <Icon name="pause" className="size-3.5" />
        </span>
      ) : (
        <span
          aria-hidden
          className={cn(
            'grid size-5.5 shrink-0 place-items-center rounded-full border-2',
            status === 'done' && 'border-ok bg-ok text-white',
            status === 'skipped' && 'border-line-strong text-muted',
            status === 'current' && 'border-accent bg-accent',
            status === 'upcoming' && 'border-line-strong',
            lap && status !== 'current' && 'border-dashed',
          )}
        >
          {STATUS_ICON[status]}
        </span>
      )}
      <span
        className={cn(
          'min-w-0 flex-1 truncate',
          pause ? 'text-sm text-muted' : status === 'current' ? 'font-semibold' : 'text-ink-soft',
          status === 'skipped' && 'text-muted line-through',
        )}
      >
        {label}
        <span className="sr-only">
          {pause
            ? status === 'current'
              ? ', now'
              : ''
            : status === 'done'
              ? ', done'
              : status === 'skipped'
                ? ', skipped'
                : status === 'current'
                  ? ', now'
                  : ''}
        </span>
      </span>
      {ms !== null ? (
        <Duration
          ms={ms}
          className={cn('text-sm', status === 'current' && !pause ? 'text-ink' : 'text-muted')}
        />
      ) : status === 'skipped' ? (
        <span className="text-xs text-muted">Skipped</span>
      ) : null}
    </>
  );
  const rowClass = cn(
    'flex min-h-11 w-full items-center gap-3 px-3.5 py-2 text-left',
    status === 'current' && !pause && 'bg-accent-soft/60',
  );
  return (
    <li data-status={status} data-testid={onOpen ? undefined : testId}>
      {onOpen ? (
        <button
          type="button"
          className={cn(rowClass, 'transition-colors hover:bg-sunken')}
          data-testid={testId}
          onClick={onOpen}
        >
          {body}
          <Icon name="chevronRight" className="size-4 shrink-0 text-muted" />
        </button>
      ) : (
        <div className={rowClass}>
          {body}
          {chevronColumn ? (
            <Icon name="chevronRight" className="invisible size-4 shrink-0" />
          ) : null}
        </div>
      )}
    </li>
  );
}

/** Idle: the topic's steps, and Start (with Resume under it while the last stop is resumable). */
export function RunStart({
  steps,
  disabled,
  busy,
  onStart,
  reopen = null,
  note,
  appearance = null,
}: {
  steps: readonly TimerStep[];
  disabled: boolean;
  busy: boolean;
  onStart: () => void;
  reopen?: ReopenOffer | null;
  note?: React.ReactNode;
  /** The topic's colours (appearance.md §6.4): Start fills with its tint. */
  appearance?: Appearance | null | undefined;
}) {
  return (
    <>
      <Card className="flex flex-col gap-5 p-5 sm:p-6" aria-label="Run">
        <div className="@container flex flex-col items-center gap-1 text-center">
          <Duration ms={0} className={cn(clockClass('total', 0), 'text-muted')} />
          <p className="text-[0.95rem] text-muted">
            {steps.length === 0
              ? 'One tap starts the timer; Stop saves it.'
              : `${String(steps.length)} ${steps.length === 1 ? 'step' : 'steps'}, timed in order.`}
          </p>
        </div>
        {steps.length > 0 ? (
          <ol className="flex flex-col divide-y divide-dashed divide-line rounded-2xl border border-line">
            {steps.map((s) => (
              <Row key={s.key} status="upcoming" label={s.label} ms={null} />
            ))}
          </ol>
        ) : null}
        {note}
      </Card>
      <StickyActions>
        <div className="flex flex-1 flex-col gap-2 sm:flex-none sm:flex-row-reverse">
          <Button
            size="lg"
            variant={appearance?.color ? 'topic' : 'primary'}
            className="w-full sm:w-auto"
            disabled={disabled}
            loading={busy}
            icon={<Icon name="play" strokeWidth={2.4} />}
            onClick={onStart}
          >
            Start
          </Button>
          {reopen ? (
            <Button
              size="lg"
              variant="secondary"
              data-testid="run-reopen"
              aria-label={actionLabel({ type: 'reopen', target: '' }, reopen.topic)}
              disabled={disabled || busy}
              icon={<Icon name="restore" className="size-4.5" strokeWidth={2.4} />}
              onClick={reopen.onReopen}
            >
              Resume · {fmtDuration(reopen.totalMs)}
            </Button>
          ) : null}
        </div>
      </StickyActions>
    </>
  );
}

/** The run's state with a backdated `kind` at `t` (for the sheet's subtitle and preview). */
function withBackdate(kind: BackdateKind, run: LocalRun, ctx: RunContext, t: number) {
  const timer = { steps: ctx.steps ?? [], laps: ctx.laps ?? [] };
  try {
    const before = fold(run.id, timer, run.events);
    return {
      before,
      after: fold(run.id, timer, [...run.events, candidate(kind, 'preview', t, before)]),
    };
  } catch {
    return null;
  }
}

/** What the backdated tap opens ("Start Rest 2", lap-move.md §2.4); none for a pause. */
function backdateSubtitle(
  kind: BackdateKind,
  run: LocalRun,
  ctx: RunContext,
  t: number,
): string | null {
  if (kind === 'pause') return null;
  const label = withBackdate(kind, run, ctx, t)?.after.open?.label;
  return label ? `Start ${label}` : null;
}

/**
 * The preview line (§4.1): for a Lap or Next, the open segment's time if it closed at `t`
 * and the new one's at the anchor ("Lap 3 would be 2:10 → Lap 4 0:30"); for a Pause, when it
 * starts and the total it leaves.
 */
function backdatePreview(
  kind: BackdateKind,
  run: LocalRun,
  ctx: RunContext,
  t: number,
  anchor: number,
): string {
  const folded = withBackdate(kind, run, ctx, t);
  if (!folded) return '';
  const { before, after } = folded;
  if (kind === 'pause') {
    return `Paused from ${clockTime(t)} · total ${fmtDuration(activeMs(after, anchor))}`;
  }
  const closed = after.segments.at(-1);
  if (!before.open || !after.open || !closed) return '';
  return `${before.open.label} would be ${fmtDuration(closed.active_ms)} → ${after.open.label} ${fmtDuration(segmentMs(after, anchor))}`;
}
