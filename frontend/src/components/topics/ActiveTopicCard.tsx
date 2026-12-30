/**
 * The home card of a topic with an open run (active-surfaces.md §6.2, the PWA side of §3.2),
 * laid out top down: the header (glyph and name; the "…" of the topic's pages,
 * `TopicPagesMenu`); the time (the open segment's clock as big as fits, and beside it
 * the segment's label, the next alert and the run's total); then one row of Lap, Stop and
 * Pause/Resume whose widths say whether the run is running or paused. No status pill. The
 * whole card opens the run panel. Idle and finishing topics keep `TopicTile`'s layout.
 */
import type { CSSProperties } from 'react';
import { Link } from 'react-router';

import type { TopicSummary } from '../../client';
import { topicStyle, type Appearance } from '../../lib/appearance';
import type { LocalRun } from '../../lib/runs/localView';
import type { Timer } from '../../lib/runs/types';
import { activeMs, alertLine, headline as runHeadline, segmentMs } from '../runs/model';
import { useRunControlsOnScreen } from '../runs/onScreen';
import { Duration, useServerNow } from '../runs/RunClock';
import { cn } from '../ui/cn';
import { Icon, type IconName } from '../ui/Icon';
import { TopicGlyph } from '../ui/TopicGlyph';
import { TopicPagesMenu } from './TopicPagesMenu';

/**
 * The topic as the card reads it. `appearance` (appearance.md §1.1) is optional until the
 * generated `TopicSummary` carries it; without it the card is the brand accent.
 */
export type CardTopic = Pick<TopicSummary, 'id' | 'slug' | 'name'> & {
  appearance?: Appearance | null | undefined;
};

/** One of the card's buttons, as its controls source renders it (`useActiveCardControls`). */
export interface CardButton {
  title: string;
  /** The accessible name. */
  label: string;
  icon: IconName;
  disabled: boolean;
  onTap: () => void;
}

/**
 * The card's controls, in the button row in this order: the primary (Lap/Next), Stop, then
 * Pause or Resume. A null slot isn't shown.
 */
export interface CardControls {
  primary: CardButton | null;
  stop: CardButton | null;
  /** Pause while running, Resume while paused: `paused` says which. */
  pauseResume: (CardButton & { paused: boolean }) | null;
}

/**
 * The card's theme (appearance.md §4.2): the topic's tint variables on the card, read by the
 * one `topic-tint` utility set, which falls back to the accent for a topic without a colour.
 */
export function cardTint(topic: CardTopic): {
  style: CSSProperties;
  card: string;
  bar: string;
} {
  return {
    style: topicStyle(topic.appearance),
    card: 'border-topic-tint/45 bg-topic-tint-soft',
    bar: 'bg-topic-tint',
  };
}

/**
 * Whether the run is a queued `reopen` the server hasn't acked (the "Resuming…" projection,
 * timers2.md §5.3): the card shows "Resuming…" and no controls until the ack (§3.3, §6.3).
 */
export const isResuming = (run: Pick<LocalRun, 'resuming'>): boolean => run.resuming;

/**
 * The button row's buttons: 56 px, sized by `flex-grow` from a zero basis, which springs (an
 * overshooting curve) when the state changes, and snaps under reduced motion. No side padding
 * or border (outlines are inset rings), so nothing floors a width and the shares stay exact. Each is a
 * container, so a narrow one shows its icon alone. A long label ("Next: {long step}") wraps
 * rather than being cut off. A disabled button still takes the tap (no `pointer-events-none`),
 * so a tap in the cooldown never falls through to the card's link.
 */
const HOUR_MS = 3_600_000;

const CONTROL =
  '@container inline-flex min-h-14 min-w-11 basis-0 select-none items-center justify-center gap-2 rounded-full px-0 py-2 text-center text-base leading-tight font-semibold transition-[flex-grow,background-color,filter,transform] duration-500 ease-[cubic-bezier(0.34,1.56,0.64,1)] active:scale-[0.97] motion-reduce:transition-none motion-reduce:active:scale-none disabled:cursor-not-allowed disabled:opacity-50 @max-[21rem]:grow-0 @max-[21rem]:basis-auto';

export function ActiveTopicCard({
  topic,
  run,
  timer,
  controls,
  resuming = false,
}: {
  topic: CardTopic;
  /** The topic's open run (running or paused). */
  run: LocalRun;
  /** The run's pinned version's timer; null while the steps aren't known. */
  timer: Timer | null;
  controls: CardControls;
  /** A queued, unacked reopen (`isResuming`): "Resuming…" and no controls until the ack. */
  resuming?: boolean;
}) {
  const paused = run.status === 'paused';
  const now = useServerNow(!paused);
  // The card shows this run and its controls: the running bar leaves the run out (§6.3).
  useRunControlsOnScreen(run.topic_id);
  const tint = cardTint(topic);
  const tinted = topic.appearance?.color != null;
  const open = run.state.open;
  // The open segment's label ("Lap 7", "Rest · lap 4", "Shower · 1 of 4"); none with nothing open.
  const headline = open ? runHeadline(run.state, run.status, timer).text : null;
  const alert = alertLine(run.state, timer, now);
  const total = activeMs(run.state, now);
  const clockMs = open ? segmentMs(run.state, now) : total;
  // A resuming run has no controls until the ack.
  const { primary, stop, pauseResume } = resuming
    ? { primary: null, stop: null, pauseResume: null }
    : controls;
  // The row's widths say the state (§3.2): running, Lap 3 : Stop 1 : Pause 1; paused,
  // Lap 1 : Stop 2 : Resume 2.
  const wide = paused ? 'grow-2' : 'grow';
  const buttons: { b: CardButton; id: string; grow: string; look: string }[] = [];
  if (primary) {
    buttons.push({
      b: primary,
      id: 'card-primary',
      grow: paused ? 'grow' : 'grow-3',
      look: 'bg-topic-tint text-topic-on-tint shadow-[0_1px_0_rgb(0_0_0/0.15),inset_0_1px_0_rgb(255_255_255/0.2)] hover:brightness-110',
    });
  }
  if (stop) {
    buttons.push({
      b: stop,
      id: 'card-stop',
      grow: wide,
      // The brand accent; outlined on an untinted topic, whose Lap is the accent already.
      look: tinted
        ? 'bg-accent text-on-accent shadow-[0_1px_0_rgb(0_0_0/0.15),inset_0_1px_0_rgb(255_255_255/0.2)] hover:bg-accent-strong'
        : 'bg-surface text-accent ring-2 ring-accent ring-inset hover:bg-accent-soft',
    });
  }
  if (pauseResume) {
    buttons.push({
      b: pauseResume,
      id: pauseResume.paused ? 'card-resume' : 'card-pause',
      grow: wide,
      look: 'bg-surface text-ink ring-1 ring-line-strong ring-inset hover:bg-sunken hover:ring-ink/40',
    });
  }

  return (
    <article
      aria-label={topic.name}
      data-testid="active-card"
      data-state={paused ? 'paused' : 'running'}
      style={tint.style}
      className={cn(
        '@container relative flex overflow-hidden rounded-card border shadow-card transition-[border-color]',
        tint.card,
      )}
    >
      <span aria-hidden className={cn('absolute inset-y-0 left-0 w-1', tint.bar)} />
      <div className="flex min-w-0 flex-1 flex-col gap-3 py-3 pr-3 pl-5">
        {/* Header: the topic, and the "…" of its pages. */}
        <div className="flex min-w-0 items-center gap-2">
          <h2 className="flex min-w-0 flex-1 items-center gap-2 font-display text-[1.2rem] leading-tight font-semibold tracking-tight">
            <span aria-hidden className="contents">
              <TopicGlyph appearance={topic.appearance} name={topic.name} size={24} />
            </span>
            {/* The whole card opens the run panel; its controls sit above this overlay. */}
            <Link
              to={`/t/${topic.slug}/record`}
              data-testid="card-title"
              className="min-w-0 after:absolute after:inset-0 after:rounded-card"
            >
              {topic.name}
            </Link>
          </h2>
          <span className="relative z-10">
            <TopicPagesMenu topic={topic} testId="card-menu" />
          </span>
        </div>

        {/* The time: the open segment's clock as big as the card allows; beside it (under it on
            a narrow card) what is being timed, the next alert and the run's total. */}
        <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
          <Duration
            ms={clockMs}
            label={open ? 'Segment' : 'Total'}
            testId="card-clock"
            className={cn(
              'block leading-none font-semibold tracking-tight',
              // "1:02:03" is seven characters to "2:03"'s four: smaller, so it fits the card.
              clockMs >= HOUR_MS ? 'text-[min(4.5rem,14cqi)]' : 'text-[min(4.5rem,24cqi)]',
              paused && 'text-muted',
            )}
          />
          <div className="flex min-w-0 flex-col items-end gap-1 text-right @max-[21rem]:items-start @max-[21rem]:text-left">
            {headline ? (
              <p
                data-testid="card-lap"
                className="font-display text-[1.05rem] leading-tight font-semibold"
              >
                {headline}
              </p>
            ) : null}
            {alert ? (
              <p data-testid="card-alert" className="text-[0.8rem] font-medium text-ink-soft">
                <Icon name="bell" className="mr-1 inline size-3.5 align-[-2px]" />
                {alert}
              </p>
            ) : null}
            {open ? (
              <p data-testid="card-total" className="flex flex-col leading-tight">
                <span
                  aria-hidden
                  className="text-[0.7rem] font-semibold tracking-wide text-muted uppercase"
                >
                  total
                </span>
                <Duration
                  ms={total}
                  label="Total"
                  className="text-xl font-semibold text-ink-soft"
                />
              </p>
            ) : null}
          </div>
        </div>
        {/* The state for screen readers; the buttons show it on screen (Pause or Resume). */}
        <span className="sr-only" data-testid="card-state">
          {resuming ? 'Resuming' : paused ? 'Paused' : 'Running'}
        </span>

        {buttons.length > 0 ? (
          // Lap, Stop, Pause/Resume in one row, their widths by state, springing between them;
          // stacked full width when the text is large (a card under 21rem, §7).
          <div className="relative z-10 flex gap-2 @max-[21rem]:flex-col">
            {buttons.map(({ b, id, grow, look }) => (
              <button
                key={id.replace('resume', 'pause')}
                type="button"
                data-testid={id}
                aria-label={b.label}
                disabled={b.disabled}
                onClick={b.onTap}
                className={cn(CONTROL, grow, look)}
              >
                <Icon name={b.icon} className="size-5 shrink-0" strokeWidth={2.6} />
                {/* Only the icon in a narrow slot; the name stays the accessible one. */}
                <span className="min-w-0 [overflow-wrap:anywhere] @max-[5.5rem]:sr-only">
                  {b.title}
                </span>
              </button>
            ))}
          </div>
        ) : resuming ? (
          <p data-testid="card-resuming" className="text-[0.95rem] font-semibold text-muted">
            Resuming…
          </p>
        ) : null}
      </div>
    </article>
  );
}
