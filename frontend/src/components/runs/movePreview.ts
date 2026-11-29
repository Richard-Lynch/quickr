/**
 * The Move sheet's preview line (lap-move.md §4.1): the run's events with a hypothetical
 * move of `target` to `to`, folded, read for the times the move changes. A boundary between
 * segments k − 1 and k: "Run 1 2:10 → Rest 1 0:50" (the open segment's time at `now`); a
 * pause edge: "Paused 0:40". Empty when the events don't fold here.
 */
import { fold, type MoveTarget } from '../../lib/runs/fold';
import { fmtDuration } from '../../lib/runs/format';
import type { FoldTimer, RunEvent, RunState } from '../../lib/runs/types';
import { segmentMs } from './model';

/** The run's state with a move of `target` to `to`, or null when it doesn't fold. */
export function withMove(
  runId: string,
  timer: FoldTimer,
  events: readonly RunEvent[],
  target: string,
  to: number,
  at: number,
): RunState | null {
  const move: RunEvent = {
    id: 'move-preview',
    type: 'move',
    at,
    seg: null,
    step: null,
    pause_id: null,
    target,
    to,
  };
  try {
    return fold(runId, timer, [...events, move]);
  } catch {
    return null;
  }
}

export function movePreview(
  runId: string,
  timer: FoldTimer,
  events: readonly RunEvent[],
  target: MoveTarget,
  to: number,
  now: number,
): string {
  const after = withMove(runId, timer, events, target.target, to, Math.max(now, to + 1));
  if (after === null) return '';
  if (target.kind === 'boundary') {
    const k = target.index;
    const prev = after.segments[k - 1];
    if (!prev) return '';
    const closed = after.segments[k];
    const open = after.open?.index === k ? after.open : null;
    const cur = closed
      ? { label: closed.label, ms: closed.active_ms }
      : open
        ? { label: open.label, ms: segmentMs(after, now) }
        : null;
    const head = `${prev.label} ${fmtDuration(prev.active_ms)}`;
    return cur ? `${head} → ${cur.label} ${fmtDuration(cur.ms)}` : head;
  }
  const edge = target.kind === 'pause_start' ? 'start_id' : 'end_id';
  const pause = after.pauses.find((p) => p[edge] === target.target);
  if (pause) return `Paused ${fmtDuration(pause.end - pause.start)}`;
  // The open pause's start: paused until now.
  if (target.kind === 'pause_start' && after.paused_since !== null)
    return `Paused ${fmtDuration(Math.max(0, now - after.paused_since))} so far`;
  return '';
}
