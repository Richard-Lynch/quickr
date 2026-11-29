/**
 * The adjust-time sheet (lap-move.md §4.1), shared by "Lap earlier…" (Phase A, `mode`
 * `backdate`) and Move (Phase B, `mode` `move`): a readout ("30 s ago · 14:02:31", or for a
 * move "+0:12 · 14:02:31"), a preview line, step chips (Move: −30 s … +30 s, then ±1 min in
 * a second row), a ±1 s fine stepper and a scrubber over the allowed range, with Cancel and
 * Confirm ("Move to 14:02:31"). iOS: `QuickrUI/Components/AdjustTimeSheet.swift`.
 *
 * - The anchor (the boundary's instant, or the stamp a plain tap would get for a new tap) and
 *   the range are frozen when the sheet opens: the sheet doesn't tick, so the value under the
 *   finger never drifts. The value starts at the anchor, and Confirm is disabled there.
 * - A chip that would leave the range is disabled; the fine stepper and the scrubber clamp to
 *   the range. The scrubber works in whole seconds from the anchor.
 * - Confirm hands the value to `onConfirm`, which re-checks it (§2.2): `changed` keeps the
 *   sheet open with the recomputed range (the value clamped into it) and the note "Something
 *   changed on this run. Pick the time again.", or "Nothing to backdate now." with only Cancel
 *   enabled when that range is empty. `done` and `closed` are the caller's to close.
 */
import { useState } from 'react';

import { fmtDuration } from '../../lib/runs/format';
import { Button } from '../ui/Button';
import { cn } from '../ui/cn';
import { Sheet } from '../ui/Sheet';

export interface AdjustRange {
  /** The earliest allowed instant, epoch ms (inclusive). */
  lo: number;
  /** The latest allowed instant, epoch ms (inclusive). */
  hi: number;
}

/** What a confirm came to (the caller's re-check). */
export type AdjustOutcome =
  /** Sent: the caller closes the sheet. */
  | { kind: 'done' }
  /** The run is no longer open (or can't be tapped): the caller closes the sheet. */
  | { kind: 'closed' }
  /** The check failed: pick again within `range` (null: nothing can be picked). */
  | { kind: 'changed'; range: AdjustRange | null };

/** The live "…earlier" chips (Decision D4), in seconds. */
export const EARLIER_STEPS: readonly number[] = [-300, -60, -30, -10, -5];

/** Move's chips (Decision D4), in seconds: ±1 min goes in a second row (§4.1). */
export const MOVE_STEPS: readonly number[] = [-30, -10, -5, 5, 10, 30, -60, 60];

/**
 * What the sheet is for: `backdate` ("Lap earlier…": the readout says "30 s ago", the range
 * ends at the anchor) or `move` (a boundary's new instant: "+0:12" / "−0:30" from it, either
 * way within its window).
 */
export type AdjustMode = 'backdate' | 'move';

const pad = (n: number) => String(n).padStart(2, '0');

/** A clock time with seconds, in the device's zone: "14:02:31". */
export function clockTime(ms: number): string {
  const d = new Date(ms);
  return `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
}

/** "30 s ago", "1 min 30 s ago", "5 min ago"; "Now" at 0. */
export function agoText(ms: number): string {
  const total = Math.floor(Math.max(0, ms) / 1000);
  if (total === 0) return 'Now';
  const m = Math.floor(total / 60);
  const s = total % 60;
  if (m === 0) return `${String(s)} s ago`;
  return s === 0 ? `${String(m)} min ago` : `${String(m)} min ${String(s)} s ago`;
}

/** A move's offset from the anchor: "+0:12", "−0:30", "+1:05"; "0:00" at 0. */
export function offsetText(ms: number): string {
  const total = Math.trunc(ms / 1000);
  if (total === 0) return '0:00';
  return `${total < 0 ? '−' : '+'}${fmtDuration(Math.abs(total) * 1000)}`;
}

const plural = (n: number, unit: string) => `${String(n)} ${unit}${n === 1 ? '' : 's'}`;

/** The spoken form: "30 seconds ago", "1 minute 30 seconds ago"; "now" at 0. */
export function spokenAgo(ms: number): string {
  const total = Math.floor(Math.max(0, ms) / 1000);
  if (total === 0) return 'now';
  const m = Math.floor(total / 60);
  const s = total % 60;
  const parts = [m ? plural(m, 'minute') : '', s ? plural(s, 'second') : ''].filter(Boolean);
  return `${parts.join(' ')} ago`;
}

/** A move offset's spoken form: "12 seconds later", "1 minute earlier"; "unchanged" at 0. */
export function spokenOffset(ms: number): string {
  const total = Math.trunc(ms / 1000);
  if (total === 0) return 'unchanged';
  const n = Math.abs(total);
  const m = Math.floor(n / 60);
  const s = n % 60;
  const parts = [m ? plural(m, 'minute') : '', s ? plural(s, 'second') : ''].filter(Boolean);
  return `${parts.join(' ')} ${total < 0 ? 'earlier' : 'later'}`;
}

/** A chip's full label (§4.1 accessibility): "5 seconds earlier", "1 minute later". */
export function stepLabel(seconds: number): string {
  const n = Math.abs(seconds);
  const amount = n % 60 === 0 ? plural(n / 60, 'minute') : plural(n, 'second');
  return `${amount} ${seconds < 0 ? 'earlier' : 'later'}`;
}

/** A chip's text: "−5 s", "−1 min", "+10 s". */
function stepText(seconds: number): string {
  const n = Math.abs(seconds);
  return `${seconds < 0 ? '−' : '+'}${n % 60 === 0 ? `${String(n / 60)} min` : `${String(n)} s`}`;
}

const signed = (seconds: number) => `${seconds < 0 ? '-' : '+'}${String(Math.abs(seconds))}`;

const clamp = (v: number, r: AdjustRange) => Math.min(r.hi, Math.max(r.lo, v));

export interface AdjustTimeSheetProps {
  open: boolean;
  title: string;
  /** What the tap opens ("Start Rest 2"), beside the title; none when null. */
  subtitle?: string | null;
  /** The instant the value starts at, frozen at open (epoch ms). */
  anchor: number;
  /** The allowed instants at open. */
  range: AdjustRange;
  /** `backdate` (the default) or `move` (see {@link AdjustMode}). */
  mode?: AdjustMode;
  /** The chips, signed seconds; by default the mode's D4 set. */
  steps?: readonly number[];
  /** The preview line for a value. */
  preview: (t: number) => string;
  /** Confirm's label for a value ("Lap 0:30 ago"). */
  confirmLabel: (t: number) => string;
  /** Re-check and send. */
  onConfirm: (t: number) => Promise<AdjustOutcome>;
  onCancel: () => void;
}

export function AdjustTimeSheet(props: AdjustTimeSheetProps) {
  const { open, title, subtitle = null, onCancel } = props;
  return (
    <Sheet open={open} onClose={onCancel} title={title} description={subtitle ?? undefined}>
      {/* Mounted on every open: the value, range and note start afresh. */}
      {open ? <AdjustBody {...props} /> : null}
    </Sheet>
  );
}

function AdjustBody({
  anchor,
  range: initial,
  mode = 'backdate',
  steps = mode === 'move' ? MOVE_STEPS : EARLIER_STEPS,
  preview,
  confirmLabel,
  onConfirm,
  onCancel,
}: AdjustTimeSheetProps) {
  const [range, setRange] = useState<AdjustRange | null>(initial);
  const [value, setValue] = useState(() => clamp(anchor, initial));
  const [note, setNote] = useState<'changed' | 'empty' | null>(null);
  const [busy, setBusy] = useState(false);

  const offset = anchor - value;
  const set = (v: number) => {
    if (range) setValue(clamp(v, range));
  };
  // The scrubber, in whole seconds from the anchor (negative: earlier).
  const min = range ? Math.floor((range.lo - anchor) / 1000) : 0;
  const max = range ? Math.ceil((range.hi - anchor) / 1000) : 0;
  const position = Math.min(max, Math.max(min, Math.round((value - anchor) / 1000)));
  const off = range === null || busy;

  const confirm = async () => {
    setBusy(true);
    try {
      const out = await onConfirm(value);
      if (out.kind !== 'changed') return;
      // Still open: the recomputed range, the value clamped into it, and why.
      // A backdate never goes past the anchor; a move's window may.
      const next = out.range && {
        lo: out.range.lo,
        hi: mode === 'move' ? out.range.hi : Math.min(out.range.hi, anchor),
      };
      const usable = next !== null && next.lo <= next.hi ? next : null;
      setRange(usable);
      if (usable) setValue((v) => clamp(v, usable));
      setNote(usable ? 'changed' : 'empty');
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="flex flex-col gap-4 pb-1" data-testid="adjust-time">
      <div className="flex flex-col items-center gap-1 text-center">
        <p
          className="font-mono text-2xl font-semibold tabular"
          data-testid="adjust-time-value"
          aria-live="polite"
        >
          {mode === 'move' ? offsetText(value - anchor) : agoText(offset)} · {clockTime(value)}
        </p>
        <p className="text-sm text-ink-soft" data-testid="adjust-time-preview">
          {preview(value)}
        </p>
      </div>

      {note ? (
        <p
          role="status"
          className="rounded-xl bg-warn-soft px-3 py-2 text-sm text-warn"
          data-testid="adjust-changed"
        >
          {note === 'changed'
            ? 'Something changed on this run. Pick the time again.'
            : mode === 'move'
              ? 'Nothing to move now.'
              : 'Nothing to backdate now.'}
        </p>
      ) : null}

      <div className="flex flex-col items-center gap-2" role="group" aria-label="Steps">
        {chipRows(mode, steps).map((row) => (
          <div key={row.join()} className="flex flex-wrap justify-center gap-2">
            {row.map((s) => (
              <Button
                key={s}
                size="sm"
                variant="secondary"
                className="font-mono tabular"
                data-testid={`adjust-step-${signed(s)}`}
                aria-label={stepLabel(s)}
                disabled={off || value + s * 1000 < range.lo || value + s * 1000 > range.hi}
                onClick={() => set(value + s * 1000)}
              >
                {stepText(s)}
              </Button>
            ))}
          </div>
        ))}
      </div>

      <div className="flex items-center gap-3">
        <Button
          size="sm"
          variant="secondary"
          className="font-mono tabular"
          data-testid="adjust-minus"
          aria-label="1 second earlier"
          disabled={off || value <= range.lo}
          onClick={() => set(value - 1000)}
        >
          −1 s
        </Button>
        <input
          type="range"
          className={cn('h-11 min-w-0 flex-1 accent-accent', off && 'opacity-50')}
          data-testid="adjust-scrubber"
          aria-label="Time"
          aria-valuetext={`${mode === 'move' ? spokenOffset(value - anchor) : spokenAgo(offset)}, ${clockTime(value)}`}
          min={min}
          max={max}
          step={1}
          value={position}
          disabled={off}
          onChange={(e) => set(anchor + Number(e.target.value) * 1000)}
        />
        <Button
          size="sm"
          variant="secondary"
          className="font-mono tabular"
          data-testid="adjust-plus"
          aria-label="1 second later"
          disabled={off || value >= range.hi}
          onClick={() => set(value + 1000)}
        >
          +1 s
        </Button>
      </div>

      <div className="flex flex-col-reverse gap-2 border-t border-line pt-3 sm:flex-row sm:justify-end">
        <Button
          size="lg"
          className="sm:h-11 sm:px-5"
          data-testid="adjust-cancel"
          onClick={onCancel}
        >
          Cancel
        </Button>
        <Button
          size="lg"
          variant="primary"
          className="sm:h-11 sm:px-5"
          data-testid="adjust-confirm"
          disabled={off || value === anchor}
          loading={busy}
          onClick={() => void confirm()}
        >
          {confirmLabel(value)}
        </Button>
      </div>
    </div>
  );
}

/** The chips in rows: one for a backdate; Move's whole minutes go in a second row (§4.1). */
function chipRows(mode: AdjustMode, steps: readonly number[]): (readonly number[])[] {
  if (mode !== 'move') return [steps];
  const minutes = steps.filter((s) => s % 60 === 0);
  const seconds = steps.filter((s) => s % 60 !== 0);
  return [seconds, minutes].filter((r) => r.length > 0);
}

/** Confirm's label for a move: "Move to 14:02:31". */
export function moveLabel(t: number): string {
  return `Move to ${clockTime(t)}`;
}

/** Confirm's label for a backdated tap: "Lap 0:30 ago". */
export function agoLabel(verb: string, ms: number): string {
  return `${verb} ${fmtDuration(ms)} ago`;
}
