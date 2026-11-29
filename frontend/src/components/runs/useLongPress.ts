/**
 * A 500 ms pointer press (lap-move.md §4.2, Decision D3): "Lap earlier…" from a long press on
 * the run panel's primary (Lap/Next) and on Pause. A short tap is unchanged, a long press
 * never also taps (the click that follows it is swallowed), and the context menu (a
 * long-press callout on touch screens) is suppressed on the button. A press that moves more
 * than a few pixels is a scroll, not a press.
 */
import { useEffect, useLayoutEffect, useRef, type MouseEvent, type PointerEvent } from 'react';

export const LONG_PRESS_MS = 500;
const SLOP_PX = 10;

export interface LongPressHandlers {
  onPointerDown: (e: PointerEvent<HTMLElement>) => void;
  onPointerMove: (e: PointerEvent<HTMLElement>) => void;
  onPointerUp: () => void;
  onPointerLeave: () => void;
  onPointerCancel: () => void;
  onContextMenu: (e: MouseEvent<HTMLElement>) => void;
  /** A keyboard activation is always a tap. */
  onKeyDown: () => void;
  /** Wraps the button's own click: a click right after a long press does nothing. */
  onClick: (e: MouseEvent<HTMLElement>) => void;
}

/**
 * Handlers for a button whose plain click is `onTap` and whose long press is `onLong`. With
 * `onLong` null, only `onTap` (and no context-menu suppression).
 */
export function useLongPress(
  onTap: () => void,
  onLong: (() => void) | null,
): Partial<LongPressHandlers> & { onClick: (e: MouseEvent<HTMLElement>) => void } {
  const timer = useRef<number | null>(null);
  const fired = useRef(false);
  const origin = useRef<{ x: number; y: number } | null>(null);
  const long = useRef(onLong);
  useLayoutEffect(() => {
    long.current = onLong;
  }, [onLong]);

  const clear = () => {
    if (timer.current !== null) window.clearTimeout(timer.current);
    timer.current = null;
    origin.current = null;
  };
  useEffect(() => clear, []);

  if (onLong === null) return { onClick: () => onTap() };
  return {
    onPointerDown: (e) => {
      if (e.button !== 0) return;
      clear();
      fired.current = false;
      origin.current = { x: e.clientX, y: e.clientY };
      timer.current = window.setTimeout(() => {
        timer.current = null;
        fired.current = true;
        long.current?.();
      }, LONG_PRESS_MS);
    },
    onPointerMove: (e) => {
      const o = origin.current;
      if (o && Math.hypot(e.clientX - o.x, e.clientY - o.y) > SLOP_PX) clear();
    },
    onPointerUp: clear,
    onPointerLeave: clear,
    onPointerCancel: clear,
    onContextMenu: (e) => e.preventDefault(),
    onKeyDown: () => {
      fired.current = false;
    },
    onClick: () => {
      if (fired.current) {
        fired.current = false;
        return;
      }
      onTap();
    },
  };
}
