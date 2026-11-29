import { useQueryClient } from '@tanstack/react-query';
import { useId, useState } from 'react';
import { useNavigate } from 'react-router';

import { mapApiError } from '../../api/errors';
import { useUpdateEntry } from '../../api/mutations';
import type { EntryOut, StepInput as Step, Timing, TimingEdit } from '../../client';
import { getEntryOptions, getEntryQueryKey } from '../../client/@tanstack/react-query.gen';
import { formatDateTime } from '../../lib/dates';
import { removeControl, spokenDuration, timingRows, type TimingRow } from '../../lib/entryTiming';
import { kickOutbox } from '../../lib/outbox/client';
import { useOutbox } from '../../lib/outbox/useOutbox';
import {
  moveSource,
  MoveRefused,
  tapRun,
  type EntryRef,
  type RunContext,
} from '../../lib/runs/actions';
import { timingFromWire, timingToWire, type MoveTarget } from '../../lib/runs/fold';
import { fmtDuration } from '../../lib/runs/format';
import { hasQueuedMove, isOpen } from '../../lib/runs/localView';
import { resumableFromDetail } from './model';
import type { LapType } from '../../lib/runs/types';
import { useRuns } from '../../lib/runs/useRuns';
import { Button, IconButton } from '../ui/Button';
import { Badge, Card } from '../ui/Card';
import { cn } from '../ui/cn';
import { Icon } from '../ui/Icon';
import { ConfirmSheet, Sheet } from '../ui/Sheet';
import { useToast } from '../ui/Toast';
import { AdjustTimeSheet, clockTime, moveLabel, type AdjustOutcome } from './AdjustTimeSheet';
import { ChoiceSheet } from './ChoiceSheet';
import { movePreview } from './movePreview';
import { TimingEditor } from './TimingEditor';
import { useEntryMove, useEntryRun } from './useMoves';
import { timingFieldOf, type FieldErrors } from './timingEdit';

interface Props {
  entry: EntryOut & { timing: Timing };
  /** The run's version's steps (labels for skipped steps, and the editor's choices). */
  steps: readonly Step[];
  /** The run's version's lap types (the lap-type badges' labels, and the editor's). */
  laps?: readonly LapType[];
  /**
   * The run's context for its Remove and Resume taps (content-display.md §3.2): its topic,
   * version, steps and lap types. Null hides both.
   */
  ctx?: RunContext | null;
  /** Device time, epoch ms (Resume's window). */
  now?: () => number;
}

/** A row's Move (lap-move.md §4.3): none, disabled (with why), or the edges it can move. */
type MoveControl =
  | { kind: 'none' }
  | { kind: 'disabled' }
  | { kind: 'segment'; target: MoveTarget; label: string }
  | { kind: 'pause'; start: MoveTarget | null; end: MoveTarget | null };

/** The Move sheet open: the edge, frozen at open (lap-move.md §4.1). */
interface Moving {
  title: string;
  target: MoveTarget;
  now: number;
}

/** What a Remove asks before it is sent (content-display.md §3.2). */
interface RemoveAsk {
  target: string;
  pause: boolean;
}

/**
 * A timed entry's times on its edit page (timers.md §11.1, §11.5): start, end, total and
 * paused time, each segment and, in the same list, the pauses between the segments they fall
 * in (content-display.md §3.2, `timingRows`), the skipped steps, and Edit times. Rows are
 * `entry.timing.segment.<i>` and `entry.timing.pause.<i>`, 0-based in `timing.segments` and
 * `timing.pauses`. Beside Remove, Move (lap-move.md §4.3, `entry-timing-move-<i>`,
 * `entry-timing-pause-move-<j>`): each segment row but the first, and each pause row with a
 * movable edge, opens the adjust-time sheet over that boundary's window, a local fold v5 of the
 * run's fetched events (`useEntryMove`); a pause first asks "Move start" / "Move end" (each
 * only when movable). Without the events (offline, never fetched) Move is disabled: "Connect
 * to move times." "Edit all times…" (lap-move.md §4.3) sits beside Resume run, above the rows,
 * and its sheet warns before the first save that Resume and late taps stop working once saved.
 * The edit is a PATCH with
 * `timing` and `expected_revision`, online like every other PWA entry edit (`useUpdateEntry`);
 * the server's 422 field errors show on the fields they name.
 *
 * The form edits the times as they were when it opened, and saves against that revision. If
 * the entry has changed since (a 409 `stale_revision`, or a newer revision fetched while the
 * form is open), saving stops until the user reloads the times: a draft is never re-based
 * silently, nor saved against a revision it wasn't made from.
 */
export function TimingSection({ entry, steps, laps = [], ctx = null, now = Date.now }: Props) {
  const { items } = useOutbox();
  const { runs, deps, loaded: runsLoaded } = useRuns();
  const navigate = useNavigate();
  // A14: this device's queued removes of the run, applied to the entry's timing until the
  // ack replaces the entry (revision unchanged here, a pending mark meanwhile). Its queued
  // moves too (lap-move.md §3.5), by a local fold of the run's fetched events.
  const mv = useEntryMove(entry, ctx);
  // The same cached `getRun` as the model's: the preview folds its events.
  const fetchedRun = useEntryRun(entry);
  const projected = mv.projected;
  const pending = projected.pending;
  const timing: Timing = pending
    ? { ...timingToWire(projected.timing), skipped: [...projected.timing.skipped] }
    : entry.timing;
  const [ask, setAsk] = useState<RemoveAsk | null>(null);
  const [choosing, setChoosing] = useState<{ start: string | null; end: string | null } | null>(
    null,
  );
  const [moving, setMoving] = useState<Moving | null>(null);
  const [tapping, setTapping] = useState<'remove' | 'reopen' | null>(null);
  // A15: the server would refuse a reopen while the topic has another open run.
  const topicBusy =
    ctx !== null &&
    runs.some((r) => r.topic_id === ctx.topic.id && (isOpen(r) || r.status === 'finishing'));
  // Not before the open runs are known: an empty list then doesn't prove the topic is free.
  const canResume =
    ctx !== null && runsLoaded && !pending && !topicBusy && resumableFromDetail(entry, now());
  const update = useUpdateEntry();
  const qc = useQueryClient();
  const { toast } = useToast();
  /** What the open form edits: the times and the revision they came from. */
  const [opened, setOpened] = useState<{ revision: number; timing: Timing; at: number } | null>(
    null,
  );
  const [conflict, setConflict] = useState(false);
  const [reloading, setReloading] = useState(false);
  const editing = opened !== null;
  const stale = opened !== null && (conflict || entry.revision !== opened.revision);
  const [server, setServer] = useState<{ errors: FieldErrors; message: string | null }>({
    errors: {},
    message: null,
  });
  const label = (key: string) => steps.find((s) => s.key === key)?.label ?? key;

  const open = (revision: number, times: Timing) => {
    setServer({ errors: {}, message: null });
    setConflict(false);
    // `at` remounts the form (a fresh draft) on every open and reload.
    setOpened((o) => ({ revision, timing: times, at: (o?.at ?? 0) + 1 }));
  };

  const reload = async () => {
    setReloading(true);
    try {
      const fresh = await qc.query({
        ...getEntryOptions({ path: { entry_id: entry.id } }),
        staleTime: 0,
      });
      if (fresh.timing) open(fresh.revision, fresh.timing);
    } catch (err) {
      setServer({ errors: {}, message: mapApiError(err).message });
    } finally {
      setReloading(false);
    }
  };

  const save = async (edit: TimingEdit) => {
    if (!opened) return;
    if (pending) {
      // A remove or move queued since the form opened (here or in another tab): saving now
      // would mark the run edited and void it (timers2.md §3.6, lap-move.md §3.5).
      setServer({
        errors: {},
        message: hasQueuedMove(items, entry.id)
          ? 'A change is waiting to sync. Save once it has.'
          : 'A removal is waiting to sync. Save once it has.',
      });
      return;
    }
    try {
      await update.mutateAsync({
        path: { entry_id: entry.id },
        body: { timing: edit, expected_revision: opened.revision },
      });
      setOpened(null);
      setServer({ errors: {}, message: null });
      toast({ title: 'Times updated' });
    } catch (err) {
      const mapped = mapApiError(err);
      if (mapped.code === 'stale_revision') {
        setConflict(true);
        setServer({ errors: {}, message: null });
        void qc.invalidateQueries({ queryKey: getEntryQueryKey({ path: { entry_id: entry.id } }) });
        return;
      }
      const errors: FieldErrors = {};
      for (const fe of mapped.fieldErrors) {
        const path = timingFieldOf(fe.path);
        if (path !== null) errors[path] ??= fe.message;
      }
      setServer({ errors, message: mapped.message });
    }
  };

  /** The entry the taps are made from: the server's, as the targets are its ids (§5.3). */
  const ref = (): EntryRef => ({
    id: entry.id,
    timing: timingFromWire(entry.timing),
    revision: entry.revision,
  });

  const remove = async (target: string) => {
    if (!ctx) return;
    setTapping('remove');
    try {
      const item = await tapRun(deps, entry.id, ctx, 'remove', {}, { target, entry: ref() });
      if (item) void kickOutbox(true);
      else toast({ title: 'That can’t be removed now', tone: 'danger' });
    } catch (err) {
      toast({
        title: 'That wasn’t removed',
        description: mapApiError(err).message,
        tone: 'danger',
      });
    } finally {
      setTapping(null);
      setAsk(null);
    }
  };

  /** Open the Move sheet over event `id`'s window as it is now. */
  const openMove = (id: string, title: string) => {
    const target = mv.targetOf(id);
    if (target) setMoving({ title, target, now: now() });
  };

  const confirmMove = async (target: string, t: number): Promise<AdjustOutcome> => {
    try {
      const item = await mv.move(target, t);
      if (!item) {
        toast({ title: 'That can’t be moved now', tone: 'danger' });
        return { kind: 'closed' };
      }
      void kickOutbox(true);
      return { kind: 'done' };
    } catch (err) {
      if (err instanceof MoveRefused) {
        const w = err.window;
        return { kind: 'changed', range: w && w.min <= w.max ? { lo: w.min, hi: w.max } : null };
      }
      toast({
        title: 'That wasn’t moved',
        description: mapApiError(err).message,
        tone: 'danger',
      });
      return { kind: 'closed' };
    }
  };

  const resume = async () => {
    if (!ctx) return;
    setTapping('reopen');
    try {
      const item = await tapRun(deps, entry.id, ctx, 'reopen', {}, { entry: ref() });
      if (!item) {
        toast({ title: 'This run can’t be resumed now', tone: 'danger' });
        return;
      }
      void kickOutbox(true);
      // The run panel shows the run "Resuming…" until the ack (timers2.md §5.3).
      void navigate(`/t/${ctx.topic.slug}/record`);
    } catch (err) {
      toast({
        title: 'The run wasn’t resumed',
        description: mapApiError(err).message,
        tone: 'danger',
      });
    } finally {
      setTapping(null);
    }
  };

  const lapTypeLabel = (key: string) => laps.find((l) => l.key === key)?.label ?? key;

  const segmentLabel = (row: Extract<TimingRow, { kind: 'segment' }>) =>
    row.segment.kind === 'step' && row.segment.step ? label(row.segment.step) : row.segment.label;

  /** The row's Remove button, if it has one (content-display.md §3.2). */
  const rows = timingRows(timing);
  const controlOf = (row: TimingRow) =>
    ctx ? removeControl(row, timing) : ({ kind: 'none' } as const);
  // Every row keeps the Remove column when any row has one, so the durations line up.
  const removeColumn = rows.some((r) => controlOf(r).kind !== 'none');
  // A disabled button shows no tooltip (nor on touch): a muted note under the rows says why,
  // and each disabled Remove is described by it.
  const disabledWhyId = useId();
  const moveWhyId = useId();
  /** Why a Move is disabled: the run's events aren't here, or a change is waiting to sync. */
  const moveWhy = !mv.available ? mv.unavailable : pending ? 'Waiting for a change to sync.' : null;

  /**
   * The row's Move (lap-move.md §4.3): by Remove's rules (none for null ids or an edited
   * entry), disabled while a remove or move of the run is pending (the rows are a projection
   * until the ack) and while the run's events aren't here.
   */
  const moveOf = (row: TimingRow): MoveControl => {
    if (!ctx || timing.edited) return { kind: 'none' };
    if (row.kind === 'segment') {
      if (row.index === 0 || row.segment.event_id === null) return { kind: 'none' };
      if (!mv.available || pending) return { kind: 'disabled' };
      const target = mv.targetOf(row.segment.event_id);
      return target?.kind === 'boundary'
        ? { kind: 'segment', target, label: segmentLabel(row) }
        : { kind: 'none' };
    }
    if (row.pause.start_id === null && row.pause.end_id === null) return { kind: 'none' };
    if (!mv.available || pending) return { kind: 'disabled' };
    const start = mv.targetOf(row.pause.start_id);
    const end = mv.targetOf(row.pause.end_id);
    const s = start?.kind === 'pause_start' ? start : null;
    const e = end?.kind === 'pause_end' ? end : null;
    return s || e ? { kind: 'pause', start: s, end: e } : { kind: 'none' };
  };
  const moveColumn = rows.some((r) => moveOf(r).kind !== 'none');
  const moveButton = (row: TimingRow, name: string) => {
    const control = moveOf(row);
    if (control.kind === 'none')
      return moveColumn ? <span className="w-9 shrink-0" aria-hidden /> : null;
    const testId =
      row.kind === 'pause'
        ? `entry-timing-pause-move-${String(row.index)}`
        : `entry-timing-move-${String(row.index)}`;
    return (
      <IconButton
        label={`Move ${name}`}
        size="sm"
        data-testid={testId}
        disabled={control.kind === 'disabled' || tapping !== null}
        title={control.kind === 'disabled' ? undefined : `Move ${name}`}
        aria-describedby={control.kind === 'disabled' && moveWhy ? moveWhyId : undefined}
        className="-my-1.5"
        onClick={() => {
          if (control.kind === 'segment')
            openMove(control.target.target, `Move the start of ${control.label}`);
          else if (control.kind === 'pause')
            setChoosing({ start: control.start?.target ?? null, end: control.end?.target ?? null });
        }}
      >
        <Icon name="clock" className="size-4" />
      </IconButton>
    );
  };
  const removeButton = (row: TimingRow, name: string) => {
    const control = controlOf(row);
    if (control.kind === 'none')
      return removeColumn ? <span className="w-9 shrink-0" aria-hidden /> : null;
    const testId =
      row.kind === 'pause'
        ? `entry.timing.pause.remove.${String(row.index)}`
        : `entry.timing.remove.${String(row.index)}`;
    return (
      <IconButton
        label={`Remove ${name}`}
        size="sm"
        data-testid={testId}
        disabled={control.kind === 'disabled' || tapping !== null}
        title={control.kind === 'disabled' ? undefined : `Remove ${name}`}
        aria-describedby={control.kind === 'disabled' ? disabledWhyId : undefined}
        className="-my-1.5 hover:bg-danger-soft hover:text-danger"
        onClick={() => {
          if (control.kind === 'remove')
            setAsk({ target: control.target, pause: row.kind === 'pause' });
        }}
      >
        <Icon name="x" className="size-4" />
      </IconButton>
    );
  };

  return (
    <Card className="flex flex-col gap-4 p-4 sm:p-5" role="region" aria-label="Timing">
      <header className="flex items-start gap-2">
        <div className="min-w-0 flex-1">
          <h2 className="font-display text-lg leading-tight font-semibold">Timing</h2>
          <p className="mt-0.5 text-sm text-muted">
            {formatDateTime(timing.started_at)} → {formatDateTime(timing.ended_at)}
          </p>
        </div>
        {pending ? (
          <Badge tone="info">
            <span data-testid="entry.timing.pending" className="inline-flex items-center gap-1">
              <Icon name="clock" className="size-3.5" /> Waiting to sync
            </span>
          </Badge>
        ) : null}
        {timing.edited ? <Badge tone="info">edited</Badge> : null}
        {timing.complete ? null : <Badge tone="warn">incomplete</Badge>}
      </header>
      <div className="flex items-baseline gap-3">
        <span className="font-mono text-4xl leading-none font-bold tabular" data-testid="run-total">
          {fmtDuration(timing.active_ms)}
        </span>
        {timing.paused_ms > 0 ? (
          <span className="text-sm text-muted">{fmtDuration(timing.paused_ms)} paused</span>
        ) : null}
      </div>
      <div className="flex flex-wrap gap-2">
        {canResume ? (
          <Button
            variant="primary"
            icon={<Icon name="play" />}
            data-testid="entry-resume"
            loading={tapping === 'reopen'}
            disabled={tapping !== null}
            onClick={() => void resume()}
          >
            {tapping === 'reopen' ? 'Resuming…' : 'Resume run'}
          </Button>
        ) : null}
        {/* lap-move.md §4.3: "Edit all times…", beside Resume run, above the rows so it is
            reachable without scrolling past them. A save now would mark the run edited and
            void the queued remove (timers2.md §3.6): the times can be edited once it is
            acked. */}
        <Button
          icon={<Icon name="clock" />}
          disabled={pending}
          title={
            pending
              ? hasQueuedMove(items, entry.id)
                ? 'Waiting for a change to sync'
                : 'Waiting for a removal to sync'
              : undefined
          }
          data-testid="entry-timing-edit"
          onClick={() => open(entry.revision, entry.timing)}
        >
          Edit all times…
        </Button>
      </div>
      <ol className="flex flex-col divide-y divide-dashed divide-line" aria-label="Segments">
        {rows.map((row) =>
          row.kind === 'pause' ? (
            <li
              key={`pause-${String(row.index)}`}
              className="flex items-center gap-3 py-1.5 text-sm text-muted"
              data-testid={`entry.timing.pause.${String(row.index)}`}
              aria-label={`Paused, ${spokenDuration(row.ms)}`}
            >
              <span className="grid w-5 shrink-0 place-items-start" aria-hidden>
                <Icon name="pause" className="size-3.5" />
              </span>
              <span className="flex-1">
                Paused · <span className="font-mono tabular">{fmtDuration(row.ms)}</span>
              </span>
              {moveButton(row, `pause, ${fmtDuration(row.ms)}`)}
              {removeButton(row, `pause, ${fmtDuration(row.ms)}`)}
            </li>
          ) : (
            <li
              key={`segment-${String(row.index)}`}
              className="flex items-baseline gap-3 py-1.5"
              data-testid={`entry.timing.segment.${String(row.index)}`}
            >
              <span className="w-5 shrink-0 font-mono text-xs text-muted">{row.index + 1}</span>
              <span className="flex min-w-0 flex-1 flex-wrap items-baseline gap-x-2">
                <span
                  className={cn(
                    'whitespace-nowrap',
                    row.segment.kind === 'lap' && 'text-ink-soft italic',
                  )}
                >
                  {row.segment.kind === 'step' && row.segment.step
                    ? label(row.segment.step)
                    : row.segment.label}
                </span>
                {row.segment.kind === 'lap' && row.segment.lap_type !== null ? (
                  <Badge className="self-center">
                    <span data-testid={`entry.timing.laptype.${String(row.index)}`}>
                      {lapTypeLabel(row.segment.lap_type)}
                    </span>
                  </Badge>
                ) : null}
              </span>
              {row.segment.paused_ms > 0 ? (
                <span className="text-xs text-muted">
                  {fmtDuration(row.segment.paused_ms)} paused
                </span>
              ) : null}
              <span className="font-mono text-sm font-semibold tabular">
                {fmtDuration(row.segment.active_ms)}
              </span>
              {moveButton(row, row.segment.label)}
              {removeButton(row, row.segment.label)}
            </li>
          ),
        )}
      </ol>
      {rows.some((r) => controlOf(r).kind === 'disabled') ? (
        <p id={disabledWhyId} className="text-sm text-muted" data-testid="entry.timing.remove.why">
          A lap that starts at a step boundary can’t be removed: change it with Edit all times.
        </p>
      ) : null}
      {rows.some((r) => moveOf(r).kind === 'disabled') && moveWhy ? (
        <p id={moveWhyId} className="text-sm text-muted" data-testid="entry-timing-move-why">
          {moveWhy}
        </p>
      ) : null}
      {timing.skipped.length > 0 ? (
        <p className="text-sm text-muted">Skipped: {timing.skipped.map(label).join(', ')}</p>
      ) : null}
      <ConfirmSheet
        open={ask !== null}
        onClose={() => setAsk(null)}
        onConfirm={() => {
          if (ask) void remove(ask.target);
        }}
        title={ask?.pause ? 'Remove this pause?' : 'Remove this lap?'}
        body={
          <p>{ask?.pause ? 'Its time becomes active.' : 'Its time joins the previous segment.'}</p>
        }
        confirmLabel="Remove"
        danger
        busy={tapping === 'remove'}
      />
      <ChoiceSheet
        open={choosing !== null}
        title="Move this pause"
        label="Pause edges"
        choices={[
          ...(choosing?.start
            ? [
                {
                  id: 'start',
                  testId: 'entry-timing-pause-move-start',
                  label: 'Move start',
                  icon: 'clock' as const,
                },
              ]
            : []),
          ...(choosing?.end
            ? [
                {
                  id: 'end',
                  testId: 'entry-timing-pause-move-end',
                  label: 'Move end',
                  icon: 'clock' as const,
                },
              ]
            : []),
        ]}
        onPick={(id) => {
          const target = id === 'start' ? choosing?.start : choosing?.end;
          setChoosing(null);
          if (target)
            openMove(target, id === 'start' ? 'Move the pause’s start' : 'Move the pause’s end');
        }}
        onClose={() => setChoosing(null)}
      />
      {moving ? (
        <AdjustTimeSheet
          open
          mode="move"
          title={moving.title}
          subtitle={`Currently ${clockTime(moving.target.at)}`}
          anchor={moving.target.at}
          range={{ lo: moving.target.min, hi: moving.target.max }}
          preview={(t) => {
            const source = moveSource(runs, items, entry.id, fetchedRun);
            return source
              ? movePreview(
                  source.runId,
                  { steps, laps },
                  source.events,
                  moving.target,
                  t,
                  moving.now,
                )
              : '';
          }}
          confirmLabel={moveLabel}
          onConfirm={async (t) => {
            const out = await confirmMove(moving.target.target, t);
            if (out.kind !== 'changed') setMoving(null);
            return out;
          }}
          onCancel={() => setMoving(null)}
        />
      ) : null}
      <Sheet
        open={editing}
        onClose={() => setOpened(null)}
        wide
        title="Edit times"
        description="The run’s end is the entry’s time. Resume and late taps stop working once you save."
      >
        {opened ? (
          <TimingEditor
            key={opened.at}
            timing={opened.timing}
            steps={steps}
            laps={laps}
            serverErrors={server.errors}
            serverMessage={server.message}
            saving={update.isPending}
            stale={stale ? { onReload: () => void reload(), reloading } : null}
            onSave={(edit) => void save(edit)}
            onCancel={() => setOpened(null)}
          />
        ) : null}
      </Sheet>
    </Card>
  );
}
