import { useEffect, useRef, useState } from 'react';

import type { StepInput as Step, Timing, TimingEdit } from '../../client';
import { isServerBehind } from '../../api/clientVersion';
import { LapWalk } from '../../lib/runs/fold';
import { fmtDuration } from '../../lib/runs/format';
import type { LapType } from '../../lib/runs/types';
import { Button, IconButton } from '../ui/Button';
import { Banner } from '../ui/Card';
import { Checkbox, Field, Input, Select } from '../ui/Field';
import { Icon } from '../ui/Icon';
import { cn } from '../ui/cn';
import { stepLabel } from './AdjustTimeSheet';
import {
  checkTimingDraft,
  draftFromTiming,
  joinLocal,
  localTimeNote,
  NUDGE_STEPS,
  nudgeTarget,
  withNewPause,
  withNewSegment,
  withNudge,
  withSegmentStep,
  splitLocal,
  type FieldErrors,
  type TimingDraft,
} from './timingEdit';

const LAP = '__lap__';

/** A segment's or pause's card: its times beside the remove button, or the step's select. */
const ROW =
  '@container/row grid grid-cols-[minmax(0,1fr)_auto] gap-2 rounded-xl border border-line bg-paper/40 p-3 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)_auto]';
/**
 * A time in a card too narrow to give it 16rem beside the remove button (large text, #350) takes
 * the card's whole width; a pause's start then goes under the button.
 */
const NARROW_ROW_SPAN = '@max-[19rem]/row:col-span-full';

interface Props {
  timing: Timing;
  /** The run's version's steps. */
  steps: readonly Step[];
  /**
   * The run's version's lap types: a lap row reads the label the save will give it ("Run 2",
   * timers2.md §3.2, laps relabelled in order), so adding or removing a lap shows the cycle.
   */
  laps?: readonly LapType[];
  /** Field errors from the server (paths relative to `timing`), and its banner message. */
  serverErrors: FieldErrors;
  serverMessage: string | null;
  saving: boolean;
  /**
   * Set when the entry changed since this form opened (a 409 `stale_revision`, or a newer
   * revision seen): saving is off until the user reloads the times, discarding this draft.
   */
  stale: { onReload: () => void; reloading: boolean } | null;
  onSave: (edit: TimingEdit) => void;
  onCancel: () => void;
  /**
   * The time to open at (a lap row's tap, `segments.1.ended_at`): scrolled into view, marked,
   * and its steppers focused.
   */
  focus?: string | undefined;
}

/**
 * The Edit times form (timers.md §3.8): the start, each segment's step (or lap) and end, the
 * skipped steps and the pauses. Every time has steppers under it (−1 min … +1 min) that move it
 * without typing, clamped so it never crosses its neighbours (`withNudge`). Durations update as
 * you type or step; a save sends the whole `TimingEdit`, checked first with the server's rules.
 * The server's own 422 messages show on the field they name.
 */
export function TimingEditor({
  timing,
  steps,
  laps = [],
  serverErrors,
  serverMessage,
  saving,
  stale: staleEntry,
  onSave,
  onCancel,
  focus,
}: Props) {
  const [draft, setDraft] = useState<TimingDraft>(() => draftFromTiming(timing));
  const [submitted, setSubmitted] = useState(false);
  // Server errors stand until the field they name is edited.
  const [stale, setStale] = useState<Set<string>>(new Set());
  const [errorsSeen, setErrorsSeen] = useState(serverErrors);
  if (errorsSeen !== serverErrors) {
    // A new answer from the server: every field it names shows again.
    setErrorsSeen(serverErrors);
    setStale(new Set());
  }
  // A level-3 server refuses the level-4 keys (run-epic.md §1.9): none is sent to one, and a
  // save that would need one is refused on the form.
  const checked = checkTimingDraft(draft, steps, undefined, !isServerBehind(), laps);

  const errorAt = (path: string): string | undefined =>
    (submitted ? checked.errors[path] : undefined) ??
    (stale.has(path) ? undefined : serverErrors[path]);
  const touch = (path: string) => setStale((s) => new Set(s).add(path));
  const update = (path: string, next: TimingDraft) => {
    touch(path);
    setDraft(next);
  };
  const formRef = useRef<HTMLFormElement>(null);
  useEffect(() => {
    if (!focus) return;
    // A frame on: the sheet's showModal (its parent's effect, after this one) takes the focus.
    const frame = requestAnimationFrame(() => {
      const group = formRef.current?.querySelector<HTMLElement>(
        `[data-testid="timing-nudge-${focus}"]`,
      );
      if (!group) return;
      // jsdom has no scrollIntoView.
      if ('scrollIntoView' in group) group.scrollIntoView({ block: 'center' });
      group.focus({ preventScroll: true });
    });
    return () => cancelAnimationFrame(frame);
  }, [focus]);
  const nudger = (path: string, label: string) => (
    <Nudger
      path={path}
      label={label}
      focused={path === focus}
      can={(seconds) => nudgeTarget(draft, path, seconds) !== null}
      onStep={(seconds) => update(path, withNudge(draft, path, seconds))}
    />
  );

  // Each lap row's label after the save (run-epic.md §1.2): a lap that names its type keeps
  // it, any other takes the type after the previous lap's.
  const walk = new LapWalk(laps);
  const rowLabels = draft.segments.map((seg, i) =>
    seg.kind === 'lap' ? walk.take(seg.lap_type)[1] : (checked.segments[i]?.label ?? ''),
  );

  const used = new Set(draft.segments.map((s) => s.step).filter((k) => k !== null));
  const unreached = steps.filter((s) => !used.has(s.key));
  const formError = errorAt('') ?? errorAt('segments');

  return (
    <form
      ref={formRef}
      noValidate
      className="flex flex-col gap-5"
      aria-label="Edit times"
      onSubmit={(e) => {
        e.preventDefault();
        setSubmitted(true);
        if (checked.edit && !staleEntry) onSave(checked.edit);
      }}
    >
      {staleEntry ? (
        <Banner
          tone="warn"
          title="These times changed since you opened them"
          action={
            <Button size="sm" loading={staleEntry.reloading} onClick={staleEntry.onReload}>
              Reload times
            </Button>
          }
        >
          Reloading shows the latest times and discards your edits here.
        </Banner>
      ) : serverMessage ? (
        <Banner title={serverMessage} />
      ) : null}
      {formError ? (
        <p role="alert" className="text-sm font-medium text-danger">
          {formError}
        </p>
      ) : null}

      <Field
        label="Started"
        error={errorAt('started_at')}
        hint={localTimeNote(draft.started_at) ?? undefined}
      >
        {(ids) => (
          <TimeInput
            {...ids}
            label="Started"
            value={draft.started_at}
            onChange={(value) => update('started_at', { ...draft, started_at: value })}
          />
        )}
      </Field>
      {nudger('started_at', 'Started')}

      <section aria-label="Segments" className="flex flex-col gap-2">
        <h3 className="text-sm font-semibold text-ink-soft">Segments</h3>
        <ol className="flex flex-col gap-2">
          {draft.segments.map((seg, i) => {
            const n = String(i + 1);
            const shown = checked.segments[i];
            const stepError = errorAt(`segments.${String(i)}.step`);
            const endError = errorAt(`segments.${String(i)}.ended_at`);
            return (
              <li key={seg.uid} className={ROW}>
                <Field label={`Segment ${n}`} error={stepError}>
                  {({ id, describedBy, invalid }) => (
                    <Select
                      id={id}
                      aria-describedby={describedBy}
                      aria-invalid={invalid || undefined}
                      value={seg.kind === 'lap' ? LAP : (seg.step ?? '')}
                      onChange={(e) =>
                        update(
                          `segments.${String(i)}.step`,
                          withSegmentStep(draft, i, e.target.value === LAP ? null : e.target.value),
                        )
                      }
                    >
                      {steps.map((s) => (
                        <option key={s.key} value={s.key}>
                          {s.label}
                        </option>
                      ))}
                      {seg.kind === 'step' && seg.step && !steps.some((s) => s.key === seg.step) ? (
                        <option value={seg.step}>{seg.step}</option>
                      ) : null}
                      <option value={LAP}>Lap</option>
                    </Select>
                  )}
                </Field>
                <Field
                  label={`Segment ${n} ended`}
                  error={endError}
                  className={cn('col-start-1 sm:col-start-auto', NARROW_ROW_SPAN)}
                  hint={
                    localTimeNote(seg.ended_at) ??
                    (shown?.active_ms != null
                      ? `${rowLabels[i] ?? shown.label}: ${fmtDuration(shown.active_ms)}${
                          shown.paused_ms ? ` (${fmtDuration(shown.paused_ms)} paused)` : ''
                        }`
                      : undefined)
                  }
                >
                  {(ids) => (
                    <TimeInput
                      {...ids}
                      label={`Segment ${n} ended`}
                      value={seg.ended_at}
                      onChange={(value) =>
                        update(`segments.${String(i)}.ended_at`, {
                          ...draft,
                          segments: draft.segments.map((s, j) =>
                            j === i ? { ...s, ended_at: value } : s,
                          ),
                        })
                      }
                    />
                  )}
                </Field>
                {nudger(`segments.${String(i)}.ended_at`, `Segment ${n} ended`)}
                <IconButton
                  label={`Remove segment ${n}`}
                  size="sm"
                  disabled={draft.segments.length === 1}
                  className="col-start-2 row-start-1 mt-8 self-start hover:bg-danger-soft hover:text-danger sm:col-start-3"
                  onClick={() =>
                    update('segments', {
                      ...draft,
                      segments: draft.segments.filter((_, j) => j !== i),
                    })
                  }
                >
                  <Icon name="trash" className="size-4.5" />
                </IconButton>
              </li>
            );
          })}
        </ol>
        <Button
          size="md"
          className="self-start border-dashed"
          icon={<Icon name="plus" />}
          onClick={() => update('segments', withNewSegment(draft, steps))}
        >
          Add segment
        </Button>
      </section>

      {unreached.length > 0 ? (
        <section aria-label="Steps not timed" className="flex flex-col gap-2">
          <h3 className="text-sm font-semibold text-ink-soft">Steps without a segment</h3>
          <p className="text-xs text-muted">
            Tick a step that was skipped; leave it clear if the run stopped before it.
          </p>
          {unreached.map((s) => {
            const at = draft.skipped.indexOf(s.key);
            return (
              <div key={s.key}>
                <Checkbox
                  label={`Skipped ${s.label}`}
                  checked={at >= 0}
                  onChange={(e) =>
                    update(`skipped.${String(Math.max(at, 0))}`, {
                      ...draft,
                      skipped: e.target.checked
                        ? [...draft.skipped, s.key]
                        : draft.skipped.filter((k) => k !== s.key),
                    })
                  }
                />
                {at >= 0 && errorAt(`skipped.${String(at)}`) ? (
                  <p role="alert" className="text-sm font-medium text-danger">
                    {errorAt(`skipped.${String(at)}`)}
                  </p>
                ) : null}
              </div>
            );
          })}
        </section>
      ) : null}

      <section aria-label="Pauses" className="flex flex-col gap-2">
        <h3 className="text-sm font-semibold text-ink-soft">Pauses</h3>
        {draft.pauses.length === 0 ? <p className="text-sm text-muted">No pauses.</p> : null}
        <ol className="flex flex-col gap-2">
          {draft.pauses.map((p, i) => {
            const n = String(i + 1);
            const set = (field: 'start' | 'end', value: string) =>
              update(`pauses.${String(i)}.${field}`, {
                ...draft,
                pauses: draft.pauses.map((x, j) => (j === i ? { ...x, [field]: value } : x)),
              });
            return (
              <li key={p.uid} className={ROW}>
                <Field
                  label={`Pause ${n} started`}
                  error={errorAt(`pauses.${String(i)}.start`)}
                  hint={localTimeNote(p.start) ?? undefined}
                  className={NARROW_ROW_SPAN}
                >
                  {(ids) => (
                    <TimeInput
                      {...ids}
                      label={`Pause ${n} started`}
                      value={p.start}
                      onChange={(value) => set('start', value)}
                    />
                  )}
                </Field>
                {nudger(`pauses.${String(i)}.start`, `Pause ${n} started`)}
                <Field
                  label={`Pause ${n} ended`}
                  error={errorAt(`pauses.${String(i)}.end`)}
                  hint={localTimeNote(p.end) ?? undefined}
                  className={cn('col-start-1 sm:col-start-auto', NARROW_ROW_SPAN)}
                >
                  {(ids) => (
                    <TimeInput
                      {...ids}
                      label={`Pause ${n} ended`}
                      value={p.end}
                      onChange={(value) => set('end', value)}
                    />
                  )}
                </Field>
                {nudger(`pauses.${String(i)}.end`, `Pause ${n} ended`)}
                <IconButton
                  label={`Remove pause ${n}`}
                  size="sm"
                  className="col-start-2 row-start-1 mt-8 self-start hover:bg-danger-soft hover:text-danger sm:col-start-3 @max-[19rem]/row:mt-0"
                  onClick={() =>
                    update('pauses', { ...draft, pauses: draft.pauses.filter((_, j) => j !== i) })
                  }
                >
                  <Icon name="trash" className="size-4.5" />
                </IconButton>
              </li>
            );
          })}
        </ol>
        <Button
          size="md"
          className="self-start border-dashed"
          icon={<Icon name="plus" />}
          onClick={() => update('pauses', withNewPause(draft))}
        >
          Add pause
        </Button>
      </section>

      <p className="text-sm text-ink-soft" data-testid="edited-total">
        Total{' '}
        <strong className="font-mono tabular">
          {checked.active_ms === null ? '—' : fmtDuration(checked.active_ms)}
        </strong>
        {checked.paused_ms ? (
          <span className="text-muted"> · {fmtDuration(checked.paused_ms)} paused</span>
        ) : null}
      </p>

      <div className="flex justify-end gap-2">
        <Button size="lg" onClick={onCancel}>
          Cancel
        </Button>
        <Button
          type="submit"
          variant="primary"
          size="lg"
          loading={saving}
          disabled={staleEntry !== null}
        >
          Save times
        </Button>
      </div>
    </form>
  );
}

/**
 * A time to the second, as a `datetime-local`. Where that would be cut (under 16rem: large text,
 * #350), a date input and a time-of-day input (the time the steppers move) on lines of their own
 * take its place. Both are rendered and a container query shows one; the hidden one is out of
 * the tab order and the accessibility tree.
 */
function TimeInput({
  id,
  describedBy,
  invalid,
  label,
  value,
  onChange,
}: {
  id: string;
  describedBy: string | undefined;
  invalid: boolean;
  label: string;
  value: string;
  onChange: (value: string) => void;
}) {
  const { date, time } = splitLocal(value);
  const shared = { 'aria-describedby': describedBy, 'aria-invalid': invalid || undefined };
  return (
    <div className="@container">
      <Input
        id={id}
        type="datetime-local"
        step={1}
        className="@max-[16rem]:hidden"
        {...shared}
        value={value}
        onChange={(e) => onChange(e.target.value)}
      />
      <div className="hidden flex-col gap-1.5 @max-[16rem]:flex">
        <Input
          type="date"
          aria-label={`${label}, date`}
          className="@max-[16rem]:px-2.5"
          {...shared}
          value={date}
          onChange={(e) => onChange(joinLocal(e.target.value, time))}
        />
        <Input
          type="time"
          step={1}
          aria-label={`${label}, time`}
          className="@max-[16rem]:px-2.5"
          {...shared}
          value={time}
          onChange={(e) => onChange(joinLocal(date, e.target.value))}
        />
      </div>
    </div>
  );
}

/** "−1 min", "−10 s", "+1 s": a stepper's text. */
const nudgeText = (seconds: number): string => {
  const n = Math.abs(seconds);
  return `${seconds < 0 ? '−' : '+'}${n % 60 === 0 ? `${String(n / 60)} min` : `${String(n)} s`}`;
};

/**
 * A boundary's steppers: −1 min, −10 s, −1 s, +1 s, +10 s, +1 min, each a button named in full
 * ("10 seconds earlier") in a group named after the time it moves. A step clamps at the
 * neighbours; one that can't move the time at all is disabled. `focused` marks the time a lap
 * row's tap opened the form at.
 */
function Nudger({
  path,
  label,
  can,
  onStep,
  focused,
}: {
  path: string;
  label: string;
  focused: boolean;
  can: (seconds: number) => boolean;
  onStep: (seconds: number) => void;
}) {
  return (
    <div
      role="group"
      aria-label={`Move ${label}`}
      tabIndex={focused ? -1 : undefined}
      data-focused={focused || undefined}
      className={cn(
        '@container col-span-full -mt-1 outline-none',
        focused && 'rounded-2xl bg-accent-soft p-1.5',
      )}
      data-testid={`timing-nudge-${path}`}
    >
      {/* One row of six, or two of three where they'd be cut (large text). */}
      <div className="grid grid-cols-3 gap-1 @min-[19rem]:grid-cols-6">
        {NUDGE_STEPS.map((s) => (
          <button
            key={s}
            type="button"
            aria-label={`${label}: ${stepLabel(s)}`}
            data-testid={`timing-nudge-${path}-${s < 0 ? '-' : '+'}${String(Math.abs(s))}`}
            disabled={!can(s)}
            onClick={() => onStep(s)}
            className="h-11 min-w-0 rounded-full border border-line bg-surface px-1 font-mono text-xs font-semibold whitespace-nowrap text-ink tabular hover:bg-sunken disabled:cursor-not-allowed disabled:opacity-40"
          >
            {nudgeText(s)}
          </button>
        ))}
      </div>
    </div>
  );
}
