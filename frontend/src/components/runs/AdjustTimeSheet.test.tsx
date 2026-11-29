/**
 * The adjust-time sheet (lap-move.md §4.1): the readout and its spoken form, the D4 chips (full
 * labels, disabled when they would leave the range), the clamping fine stepper and scrubber,
 * Confirm disabled at the anchor, and the re-check's two notes. Then Move mode (Phase B): the
 * signed chips in two rows, a window either side of the anchor, the "+0:12" readout and
 * "Move to 14:02:31".
 */
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { describe, expect, it, vi } from 'vitest';

import {
  agoLabel,
  agoText,
  AdjustTimeSheet,
  clockTime,
  moveLabel,
  offsetText,
  spokenAgo,
  spokenOffset,
  stepLabel,
  type AdjustOutcome,
  type AdjustRange,
} from './AdjustTimeSheet';

const S = 1000;
/** 14:02:31 local time, on a whole second. */
const ANCHOR = new Date(2026, 10, 29, 14, 3, 1).getTime();

function renderSheet(
  range: AdjustRange,
  onConfirm: (t: number) => Promise<AdjustOutcome> = () => Promise.resolve({ kind: 'done' }),
) {
  const confirm = vi.fn(onConfirm);
  const cancel = vi.fn();
  render(
    <AdjustTimeSheet
      open
      title="Lap earlier…"
      subtitle="Start Rest 2"
      anchor={ANCHOR}
      range={range}
      preview={(t) => `preview ${String((ANCHOR - t) / S)}`}
      confirmLabel={(t) => agoLabel('Lap', ANCHOR - t)}
      onConfirm={confirm}
      onCancel={cancel}
    />,
  );
  return { confirm, cancel, user: userEvent.setup() };
}

const value = () => screen.getByTestId('adjust-time-value').textContent;

describe('AdjustTimeSheet text', () => {
  it('formats the offset, its spoken form, the clock and the chip labels', () => {
    expect(agoText(0)).toBe('Now');
    expect(agoText(30 * S)).toBe('30 s ago');
    expect(agoText(90 * S)).toBe('1 min 30 s ago');
    expect(agoText(300 * S)).toBe('5 min ago');
    expect(spokenAgo(30 * S)).toBe('30 seconds ago');
    expect(spokenAgo(61 * S)).toBe('1 minute 1 second ago');
    expect(clockTime(ANCHOR - 30 * S)).toBe('14:02:31');
    expect(stepLabel(-5)).toBe('5 seconds earlier');
    expect(stepLabel(-60)).toBe('1 minute earlier');
    expect(stepLabel(-300)).toBe('5 minutes earlier');
    expect(stepLabel(10)).toBe('10 seconds later');
    expect(agoLabel('Lap', 30 * S)).toBe('Lap 0:30 ago');
  });
});

describe('AdjustTimeSheet', () => {
  it('starts at the anchor with Confirm off; −30 s reads "30 s ago · 14:02:31"', async () => {
    const { user, confirm } = renderSheet({ lo: ANCHOR - 600 * S, hi: ANCHOR });
    expect(screen.getByTestId('adjust-time')).toBeInTheDocument();
    expect(screen.getByRole('dialog', { name: 'Lap earlier…' })).toHaveTextContent('Start Rest 2');
    expect(value()).toBe('Now · 14:03:01');
    expect(screen.getByTestId('adjust-confirm')).toBeDisabled();
    expect(screen.getByTestId('adjust-plus')).toBeDisabled();

    await user.click(screen.getByTestId('adjust-step--30'));
    expect(value()).toBe('30 s ago · 14:02:31');
    expect(screen.getByTestId('adjust-time-preview')).toHaveTextContent('preview 30');
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute(
      'aria-valuetext',
      '30 seconds ago, 14:02:31',
    );
    expect(screen.getByTestId('adjust-scrubber')).toHaveValue('-30');
    const ok = screen.getByTestId('adjust-confirm');
    expect(ok).toBeEnabled();
    expect(ok).toHaveTextContent('Lap 0:30 ago');
    await user.click(ok);
    expect(confirm).toHaveBeenCalledWith(ANCHOR - 30 * S);
  });

  it('has the D4 chips with full labels, and ±1 s', async () => {
    const { user } = renderSheet({ lo: ANCHOR - 600 * S, hi: ANCHOR });
    for (const [id, name] of [
      ['adjust-step--5', '5 seconds earlier'],
      ['adjust-step--10', '10 seconds earlier'],
      ['adjust-step--30', '30 seconds earlier'],
      ['adjust-step--60', '1 minute earlier'],
      ['adjust-step--300', '5 minutes earlier'],
    ] as const) {
      expect(screen.getByTestId(id)).toHaveAccessibleName(name);
    }
    await user.click(screen.getByTestId('adjust-step--300'));
    await user.click(screen.getByTestId('adjust-step--60'));
    await user.click(screen.getByTestId('adjust-minus'));
    expect(value()).toBe('6 min 1 s ago · 13:57:00');
    await user.click(screen.getByTestId('adjust-plus'));
    expect(value()).toBe('6 min ago · 13:57:01');
  });

  it('disables a chip that would leave the range; the stepper and scrubber clamp', async () => {
    // 20.5 s back at most (the floor + 1 ms is rarely on a whole second).
    const lo = ANCHOR - 20_500;
    const { user, confirm } = renderSheet({ lo, hi: ANCHOR });
    expect(screen.getByTestId('adjust-step--30')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--60')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--300')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-step--10'));
    await user.click(screen.getByTestId('adjust-step--10'));
    // 20 s back: another 10 s would leave the range.
    expect(screen.getByTestId('adjust-step--10')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--5')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-minus'));
    // Clamped to the floor, not past it.
    expect(value()).toBe('20 s ago · 14:02:40');
    expect(screen.getByTestId('adjust-minus')).toBeDisabled();
    // The scrubber's far end clamps to the range too.
    fireEvent.change(screen.getByTestId('adjust-scrubber'), { target: { value: '-3' } });
    expect(value()).toBe('3 s ago · 14:02:58');
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute('min', '-21');
    fireEvent.change(screen.getByTestId('adjust-scrubber'), { target: { value: '-21' } });
    expect(value()).toBe('20 s ago · 14:02:40');
    await user.click(screen.getByTestId('adjust-confirm'));
    expect(confirm).toHaveBeenCalledWith(lo);
  });

  it('a failed re-check says so, keeps the sheet open and clamps into the new range', async () => {
    const { user, confirm } = renderSheet({ lo: ANCHOR - 600 * S, hi: ANCHOR }, () =>
      Promise.resolve({ kind: 'changed', range: { lo: ANCHOR - 10 * S, hi: ANCHOR + 5 * S } }),
    );
    await user.click(screen.getByTestId('adjust-step--30'));
    await user.click(screen.getByTestId('adjust-confirm'));
    expect(confirm).toHaveBeenCalledTimes(1);
    expect(await screen.findByTestId('adjust-changed')).toHaveTextContent(
      'Something changed on this run. Pick the time again.',
    );
    // Clamped to the new floor; the new range never reaches past the frozen anchor.
    expect(value()).toBe('10 s ago · 14:02:51');
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute('max', '0');
    expect(screen.getByTestId('adjust-confirm')).toBeEnabled();
  });

  it('an empty recomputed range: "Nothing to backdate now." and only Cancel', async () => {
    const { user, cancel } = renderSheet({ lo: ANCHOR - 600 * S, hi: ANCHOR }, () =>
      Promise.resolve({ kind: 'changed', range: null }),
    );
    await user.click(screen.getByTestId('adjust-step--30'));
    await user.click(screen.getByTestId('adjust-confirm'));
    await waitFor(() =>
      expect(screen.getByTestId('adjust-changed')).toHaveTextContent('Nothing to backdate now.'),
    );
    const enabled = screen
      .getAllByRole('button')
      .filter((b) => !(b as HTMLButtonElement).disabled)
      .map((b) => b.getAttribute('data-testid') ?? b.getAttribute('aria-label'));
    // The sheet's own Close (×) and Cancel.
    expect(enabled).toEqual(['Close', 'adjust-cancel']);
    expect(screen.getByTestId('adjust-scrubber')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-cancel'));
    expect(cancel).toHaveBeenCalled();
  });
});

/** Move mode over the window `range` (inclusive), anchored at the boundary's instant. */
function renderMove(
  range: AdjustRange,
  onConfirm: (t: number) => Promise<AdjustOutcome> = () => Promise.resolve({ kind: 'done' }),
) {
  const confirm = vi.fn(onConfirm);
  render(
    <AdjustTimeSheet
      open
      mode="move"
      title="Move the start of Rest 2"
      anchor={ANCHOR}
      range={range}
      preview={(t) => `preview ${String((t - ANCHOR) / S)}`}
      confirmLabel={moveLabel}
      onConfirm={confirm}
      onCancel={() => undefined}
    />,
  );
  return { confirm, user: userEvent.setup() };
}

describe('AdjustTimeSheet Move mode', () => {
  it('formats a signed offset and its spoken form', () => {
    expect(offsetText(0)).toBe('0:00');
    expect(offsetText(12 * S)).toBe('+0:12');
    expect(offsetText(-30 * S)).toBe('−0:30');
    expect(offsetText(65 * S)).toBe('+1:05');
    expect(spokenOffset(12 * S)).toBe('12 seconds later');
    expect(spokenOffset(-61 * S)).toBe('1 minute 1 second earlier');
    expect(moveLabel(ANCHOR - 30 * S)).toBe('Move to 14:02:31');
  });

  it('has the signed D4 chips, ±1 min in a second row, with full labels', () => {
    renderMove({ lo: ANCHOR - 600 * S, hi: ANCHOR + 600 * S });
    for (const [id, name] of [
      ['adjust-step--30', '30 seconds earlier'],
      ['adjust-step--10', '10 seconds earlier'],
      ['adjust-step--5', '5 seconds earlier'],
      ['adjust-step-+5', '5 seconds later'],
      ['adjust-step-+10', '10 seconds later'],
      ['adjust-step-+30', '30 seconds later'],
      ['adjust-step--60', '1 minute earlier'],
      ['adjust-step-+60', '1 minute later'],
    ] as const) {
      expect(screen.getByTestId(id)).toHaveAccessibleName(name);
    }
    expect(screen.queryByTestId('adjust-step--300')).toBeNull();
    const rows = within(screen.getByRole('group', { name: 'Steps' })).getAllByRole('button');
    expect(rows.map((b) => b.textContent)).toEqual([
      '−30 s',
      '−10 s',
      '−5 s',
      '+5 s',
      '+10 s',
      '+30 s',
      '−1 min',
      '+1 min',
    ]);
    // The minutes sit in their own row.
    const minus = screen.getByTestId('adjust-step--60');
    expect(minus.parentElement).toBe(screen.getByTestId('adjust-step-+60').parentElement);
    expect(minus.parentElement).not.toBe(screen.getByTestId('adjust-step-+5').parentElement);
  });

  it('starts at the anchor ("0:00", Confirm off) and reads "+0:12 · clock", "−0:30 · clock"', async () => {
    const { user, confirm } = renderMove({ lo: ANCHOR - 600 * S, hi: ANCHOR + 600 * S });
    expect(value()).toBe('0:00 · 14:03:01');
    expect(screen.getByTestId('adjust-confirm')).toBeDisabled();
    expect(screen.getByTestId('adjust-confirm')).toHaveTextContent('Move to 14:03:01');
    await user.click(screen.getByTestId('adjust-step-+10'));
    await user.click(screen.getByTestId('adjust-plus'));
    await user.click(screen.getByTestId('adjust-plus'));
    expect(value()).toBe('+0:12 · 14:03:13');
    expect(screen.getByTestId('adjust-time-preview')).toHaveTextContent('preview 12');
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute(
      'aria-valuetext',
      '12 seconds later, 14:03:13',
    );
    expect(screen.getByTestId('adjust-confirm')).toHaveTextContent('Move to 14:03:13');
    await user.click(screen.getByTestId('adjust-step--30'));
    await user.click(screen.getByTestId('adjust-step--10'));
    await user.click(screen.getByTestId('adjust-minus'));
    await user.click(screen.getByTestId('adjust-minus'));
    expect(value()).toBe('−0:30 · 14:02:31');
    // Back at the anchor, Confirm is off again.
    await user.click(screen.getByTestId('adjust-step-+30'));
    expect(screen.getByTestId('adjust-confirm')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-step-+5'));
    await user.click(screen.getByTestId('adjust-confirm'));
    expect(confirm).toHaveBeenCalledWith(ANCHOR + 5 * S);
  });

  it('disables chips that would leave the window on either side; the value clamps to its edges', async () => {
    // The window: 7.5 s before the anchor to 12.25 s after (inclusive min/max of a target).
    const lo = ANCHOR - 7_500;
    const hi = ANCHOR + 12_250;
    const { user, confirm } = renderMove({ lo, hi });
    expect(screen.getByTestId('adjust-step--10')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--30')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--60')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--5')).toBeEnabled();
    expect(screen.getByTestId('adjust-step-+10')).toBeEnabled();
    expect(screen.getByTestId('adjust-step-+30')).toBeDisabled();
    expect(screen.getByTestId('adjust-step-+60')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-step-+10'));
    expect(screen.getByTestId('adjust-step-+5')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-plus'));
    await user.click(screen.getByTestId('adjust-plus'));
    await user.click(screen.getByTestId('adjust-plus'));
    // Clamped at the window's last instant, not past it.
    expect(screen.getByTestId('adjust-plus')).toBeDisabled();
    expect(value()).toBe('+0:12 · 14:03:13');
    await user.click(screen.getByTestId('adjust-confirm'));
    expect(confirm).toHaveBeenLastCalledWith(hi);
    // The scrubber spans the window both ways and clamps at its far ends.
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute('min', '-8');
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute('max', '13');
    fireEvent.change(screen.getByTestId('adjust-scrubber'), { target: { value: '-8' } });
    // Whole seconds toward the anchor: 7.5 s earlier reads −0:07.
    expect(value()).toBe('−0:07 · 14:02:53');
    expect(screen.getByTestId('adjust-minus')).toBeDisabled();
    expect(screen.getByTestId('adjust-step--5')).toBeDisabled();
    await user.click(screen.getByTestId('adjust-confirm'));
    expect(confirm).toHaveBeenLastCalledWith(lo);
  });

  it('a failed re-check keeps the new window past the anchor; an empty one says "Nothing to move now."', async () => {
    let next: AdjustRange | null = { lo: ANCHOR - 5 * S, hi: ANCHOR + 20 * S };
    const { user } = renderMove({ lo: ANCHOR - 600 * S, hi: ANCHOR + 600 * S }, () =>
      Promise.resolve({ kind: 'changed', range: next }),
    );
    await user.click(screen.getByTestId('adjust-step-+30'));
    await user.click(screen.getByTestId('adjust-confirm'));
    expect(await screen.findByTestId('adjust-changed')).toHaveTextContent(
      'Something changed on this run. Pick the time again.',
    );
    // Clamped into the new window, whose end is after the anchor (unlike a backdate).
    expect(value()).toBe('+0:20 · 14:03:21');
    expect(screen.getByTestId('adjust-scrubber')).toHaveAttribute('max', '20');
    next = null;
    await user.click(screen.getByTestId('adjust-confirm'));
    await waitFor(() =>
      expect(screen.getByTestId('adjust-changed')).toHaveTextContent('Nothing to move now.'),
    );
    expect(screen.getByTestId('adjust-confirm')).toBeDisabled();
  });
});
