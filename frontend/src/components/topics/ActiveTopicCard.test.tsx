/** The active card's layout (active-surfaces.md §6.2) from its run and its controls. */
import { cleanup, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { outbox } from '../../lib/outbox/client';
import type { LocalRun } from '../../lib/runs/localView';
import type { OpenSegment, Timer } from '../../lib/runs/types';
import { lapTopic, reopens, seedStopped } from '../../test/resume';
import { renderRunApp, type Harness } from '../../test/runUi';
import {
  ActiveTopicCard,
  cardTint,
  isResuming,
  type CardControls,
  type CardTopic,
} from './ActiveTopicCard';

const topic = { id: '6f1c0000-0000-4000-8000-0000000000c1', slug: 'morning', name: 'Morning' };

/** A run started a minute ago, its open segment from 20 s in; paused from 30 s in if asked. */
function runOf(
  opts: { paused?: boolean; open?: OpenSegment | null; startedAgoMs?: number } = {},
): LocalRun {
  const start = Date.now() - (opts.startedAgoMs ?? 60_000);
  const open =
    opts.open === undefined
      ? {
          index: 1,
          kind: 'step' as const,
          step: 'shower',
          label: 'Shower',
          started_at: start + 20_000,
          lap_type: null,
          excluded: false,
          event_id: null,
          opened_by: null,
        }
      : opts.open;
  return {
    id: '0b5e0000-0000-4000-8000-0000000000c1',
    topic_id: topic.id,
    topic: null,
    version: 1,
    status: opts.paused ? 'paused' : 'running',
    state: {
      status: opts.paused ? 'paused' : 'running',
      started_at: start,
      ended_at: null,
      open,
      next_step: 'breakfast',
      paused_since: opts.paused ? start + 30_000 : null,
      segments: [],
      skipped: [],
      pauses: [],
      effects: {},
      terminal_id: null,
      next_lap_type: null,
      lap_count: 0,
      marks: [],
      last_activity_at: null,
    },
    events: [],
    aliases: [],
    server: null,
    queued: [],
    steps: null,
    requires_answers: null,
    laps: null,
    resuming: false,
    has_entry: false,
  };
}

function controlsOf(over: Partial<CardControls> = {}): CardControls & {
  taps: ReturnType<typeof vi.fn>;
} {
  const taps = vi.fn();
  const button = (title: string, icon: 'chevronRight' | 'stop' | 'pause' | 'play') => ({
    title,
    label: `${title} · Morning`,
    icon,
    disabled: false,
    onTap: () => {
      taps(title);
    },
  });
  return {
    primary: button('Next: Breakfast', 'chevronRight'),
    stop: button('Stop', 'stop'),
    pauseResume: { ...button('Pause', 'pause'), paused: false },
    ...over,
    taps,
  };
}

function renderCard(
  run: LocalRun,
  controls: CardControls,
  of: CardTopic = topic,
  resuming = false,
) {
  render(
    <MemoryRouter>
      <ActiveTopicCard topic={of} run={run} timer={null} controls={controls} resuming={resuming} />
    </MemoryRouter>,
  );
  return screen.getByRole('article', { name: 'Morning' });
}

/** The button row's test ids, in order. */
const rowOf = (card: HTMLElement) =>
  within(card)
    .getAllByRole('button')
    .map((b) => b.dataset.testid)
    .filter((id) => id !== 'card-menu');

const resumeButton = {
  title: 'Resume',
  label: 'Resume Morning',
  icon: 'play' as const,
  disabled: false,
  onTap: () => undefined,
  paused: true,
};

describe('the active card (laid out top down, §3.2, §6.2)', () => {
  it('running: the segment clock big; beside it the segment’s label and the total; no pill', () => {
    const card = renderCard(runOf(), controlsOf());
    // The segment is the big clock: 0:40 in (from 20 s of a 60 s run); the total is 1:00.
    const clock = within(card).getByTestId('card-clock');
    expect(clock).toHaveTextContent(/^Segment 0:4\d$/);
    expect(clock).toHaveClass('font-mono', 'tabular', 'text-[min(4.5rem,24cqi)]');
    expect(clock).not.toHaveClass('text-muted');
    expect(within(card).getByTestId('card-lap')).toHaveTextContent(/^Shower$/);
    expect(within(card).getByTestId('card-total')).toHaveTextContent(/^total\s*Total 1:0\d$/);
    // The label sits above the total, the two stacked beside the clock.
    const lap = within(card).getByTestId('card-lap');
    const totalEl = within(card).getByTestId('card-total');
    expect(lap.parentElement).toBe(totalEl.parentElement);
    expect(lap.compareDocumentPosition(totalEl) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    // No status pill: the buttons say the state; screen readers get it in words.
    expect(within(card).queryByTestId('card-status')).toBeNull();
    expect(card.querySelector('.rounded-full.bg-accent-soft, [class*="badge"]')).toBeNull();
    expect(within(card).getByTestId('card-state')).toHaveTextContent('Running');
    expect(card).toHaveAttribute('data-state', 'running');
    expect(within(card).queryByTestId('card-alert')).toBeNull();
  });

  it('running: Lap, Stop, Pause in one row, in that order, widths 3 : 1 : 1; it taps them', async () => {
    const controls = controlsOf();
    const card = renderCard(runOf(), controls);
    expect(rowOf(card)).toEqual(['card-primary', 'card-stop', 'card-pause']);
    const primary = within(card).getByTestId('card-primary');
    const stop = within(card).getByTestId('card-stop');
    const pause = within(card).getByTestId('card-pause');
    expect(primary).toHaveClass('grow-3');
    expect(stop).toHaveClass('grow');
    expect(pause).toHaveClass('grow');
    // One row, sharing the row's width from a zero basis; stacked when the card is narrow.
    expect(primary.parentElement).toBe(pause.parentElement);
    expect(primary.parentElement).toHaveClass('flex', '@max-[21rem]:flex-col');
    expect(primary).toHaveAccessibleName('Next: Breakfast · Morning');
    expect(stop).toHaveAccessibleName('Stop · Morning');
    expect(pause).toHaveAccessibleName('Pause · Morning');
    await userEvent.click(primary);
    await userEvent.click(stop);
    await userEvent.click(pause);
    expect(controls.taps.mock.calls).toEqual([['Next: Breakfast'], ['Stop'], ['Pause']]);
  });

  it('paused: Lap, Stop, Resume at 1 : 2 : 2, the clock stopped and dimmed', () => {
    const card = renderCard(runOf({ paused: true }), controlsOf({ pauseResume: resumeButton }));
    expect(rowOf(card)).toEqual(['card-primary', 'card-stop', 'card-resume']);
    expect(within(card).getByTestId('card-primary')).toHaveClass('grow');
    expect(within(card).getByTestId('card-primary')).not.toHaveClass('grow-3');
    expect(within(card).getByTestId('card-stop')).toHaveClass('grow-2');
    expect(within(card).getByTestId('card-resume')).toHaveClass('grow-2');
    expect(within(card).getByTestId('card-resume')).toHaveAccessibleName('Resume Morning');
    expect(within(card).queryByTestId('card-pause')).toBeNull();
    const clock = within(card).getByTestId('card-clock');
    expect(clock).toHaveTextContent('Segment 0:10');
    expect(clock).toHaveClass('text-muted');
    expect(within(card).getByTestId('card-total')).toHaveTextContent('0:30');
    expect(within(card).getByTestId('card-state')).toHaveTextContent('Paused');
    expect(card).toHaveAttribute('data-state', 'paused');
    expect(within(card).queryByTestId('card-status')).toBeNull();
  });

  it('the widths spring between the states (an overshooting curve), and snap under reduced motion', () => {
    const card = renderCard(runOf(), controlsOf());
    for (const id of ['card-primary', 'card-stop', 'card-pause']) {
      const b = within(card).getByTestId(id);
      expect(b).toHaveClass(
        'basis-0',
        'transition-[flex-grow,background-color,filter,transform]',
        'ease-[cubic-bezier(0.34,1.56,0.64,1)]',
        'motion-reduce:transition-none',
      );
      // 56 px tall, never narrower than 44 px; a narrow one shows its icon alone.
      expect(b).toHaveClass('min-h-14', 'min-w-11', '@container', 'px-0');
      expect(b.querySelector('span')).toHaveClass('@max-[5.5rem]:sr-only');
    }
  });

  it('Pause becomes Resume in the same button, so its width animates rather than remounting', () => {
    const { rerender } = render(
      <MemoryRouter>
        <ActiveTopicCard topic={topic} run={runOf()} timer={null} controls={controlsOf()} />
      </MemoryRouter>,
    );
    const pause = screen.getByTestId('card-pause');
    rerender(
      <MemoryRouter>
        <ActiveTopicCard
          topic={topic}
          run={runOf({ paused: true })}
          timer={null}
          controls={controlsOf({ pauseResume: resumeButton })}
        />
      </MemoryRouter>,
    );
    expect(screen.getByTestId('card-resume')).toBe(pause);
    expect(pause).toHaveClass('grow-2');
  });

  it('Stop is the brand accent; outlined in it on an untinted topic, whose Lap is the accent', () => {
    const plain = renderCard(runOf(), controlsOf());
    expect(within(plain).getByTestId('card-stop')).toHaveClass('ring-accent', 'text-accent');
    expect(within(plain).getByTestId('card-pause')).toHaveClass('ring-line-strong', 'bg-surface');
    cleanup();
    const themed: CardTopic = {
      ...topic,
      appearance: { color: 'green', icon: null, tags: [] },
    };
    const card = renderCard(runOf(), controlsOf(), themed);
    expect(within(card).getByTestId('card-stop')).toHaveClass('bg-accent', 'text-on-accent');
    expect(within(card).getByTestId('card-primary')).toHaveClass('bg-topic-tint');
  });

  it('a typed lap: its label and the next alert beside the clock; the primary names the next type', () => {
    const timer: Timer = {
      steps: [],
      laps: [
        {
          key: 'run',
          label: 'Run',
          alerts: [{ key: 'cue', label: 'Cue', at: '50s', at_ms: 50_000 }],
        },
        { key: 'rest', label: 'Rest', alerts: [] },
      ],
      variables: [],
    };
    const run = runOf({
      open: {
        index: 0,
        kind: 'lap',
        step: null,
        label: 'Run',
        started_at: Date.now() - 20_000,
        lap_type: 'run',
        excluded: false,
        event_id: null,
        opened_by: 'start',
      },
    });
    render(
      <MemoryRouter>
        <ActiveTopicCard
          topic={topic}
          run={run}
          timer={timer}
          controls={controlsOf({
            primary: {
              title: 'Lap → Rest',
              label: 'Lap, then Rest',
              icon: 'flag',
              disabled: false,
              onTap: () => undefined,
            },
          })}
        />
      </MemoryRouter>,
    );
    const card = screen.getByRole('article', { name: 'Morning' });
    expect(within(card).getByTestId('card-lap')).toHaveTextContent(/^Run · lap 1$/);
    expect(within(card).getByTestId('card-alert')).toHaveTextContent(/^Cue · in 0:(29|30)$/);
    // In the stack beside the clock, between the label and the total.
    const alert = within(card).getByTestId('card-alert');
    expect(alert.parentElement).toBe(within(card).getByTestId('card-total').parentElement);
    expect(within(card).getByTestId('card-primary')).toHaveTextContent('Lap → Rest');
  });

  it('leaves out an empty slot: no second Stop beside a Stop primary', () => {
    const controls = controlsOf();
    const card = renderCard(runOf(), { ...controls, primary: controls.stop, stop: null });
    expect(within(card).getByTestId('card-primary')).toHaveTextContent('Stop');
    expect(within(card).queryByTestId('card-stop')).toBeNull();
    expect(within(card).getAllByRole('button', { name: /^Stop/ })).toHaveLength(1);
  });

  it('a disabled control still takes the tap: it never falls through to the card’s link', () => {
    const controls = controlsOf();
    const card = renderCard(runOf(), {
      ...controls,
      primary: controls.primary && { ...controls.primary, disabled: true },
    });
    const primary = within(card).getByTestId('card-primary');
    expect(primary.className).not.toMatch(/pointer-events-none/);
    expect(primary).toBeDisabled();
    expect(within(card).getByTestId('card-stop')).toBeEnabled();
    // A long unbroken label breaks inside the button rather than being clipped.
    expect(within(primary).getByText('Next: Breakfast')).toHaveClass('[overflow-wrap:anywhere]');
  });

  it('shows no button row without controls, only the topic pages', () => {
    const card = renderCard(runOf(), { primary: null, stop: null, pauseResume: null });
    expect(
      within(card)
        .getAllByRole('button')
        .map((b) => b.dataset.testid),
    ).toEqual(['card-menu']);
  });

  it('the "…" lists the topic’s stats, entries, builder and settings', async () => {
    const card = renderCard(runOf(), controlsOf());
    const menu = within(card).getByRole('button', { name: 'Morning: topic pages' });
    expect(screen.queryByRole('list', { name: 'Topic pages' })).toBeNull();
    await userEvent.click(menu);
    // The sheet is a dialog named after the topic.
    expect(screen.getByRole('dialog', { name: 'Morning' })).toBeInTheDocument();
    const pages = screen.getByRole('list', { name: 'Topic pages' });
    expect(
      within(pages)
        .getAllByRole('link')
        .map((a) => [a.textContent, a.getAttribute('href')]),
    ).toEqual([
      ['Stats', '/t/morning'],
      ['Entries', '/t/morning/entries'],
      ['Edit questions', '/t/morning/edit'],
      ['Topic settings', '/t/morning/settings'],
    ]);
  });

  it('an hour-long clock is smaller, so "1:02:03" fits the card rather than being clipped', () => {
    const card = renderCard(runOf({ open: null, startedAgoMs: 3_723_000 }), controlsOf());
    const clock = within(card).getByTestId('card-clock');
    expect(clock).toHaveTextContent(/^Total 1:02:0\d$/);
    expect(clock).toHaveClass('text-[min(4.5rem,14cqi)]');
    expect(clock).not.toHaveClass('text-[min(4.5rem,24cqi)]');
  });

  it('with nothing open: the total is the big clock, with no label or total beside it', () => {
    const card = renderCard(runOf({ open: null }), controlsOf());
    expect(within(card).getByTestId('card-clock')).toHaveTextContent(/^Total 1:0\d$/);
    expect(within(card).queryByTestId('card-lap')).toBeNull();
    expect(within(card).queryByTestId('card-total')).toBeNull();
  });

  it('opens the run panel from anywhere else: one link, to the record page', () => {
    const card = renderCard(runOf(), controlsOf());
    const links = within(card).getAllByRole('link');
    expect(links).toHaveLength(1);
    expect(links[0]).toHaveAccessibleName('Morning');
    expect(links[0]).toHaveAttribute('href', '/t/morning/record');
  });

  it('is the brand accent for a topic without a colour, with its initial', () => {
    const card = renderCard(runOf(), controlsOf());
    expect(card).toHaveClass('border-topic-tint/45', 'bg-topic-tint-soft');
    expect(card.getAttribute('style')).toBeNull();
    expect(card.querySelector('span[aria-hidden].bg-topic-tint')).not.toBeNull();
    expect(within(card).getByTestId('card-primary')).toHaveClass(
      'bg-topic-tint',
      'text-topic-on-tint',
    );
    // The glyph is decoration here: the name is the card's (and its link's) name.
    expect(card.querySelector('[aria-hidden] [role="img"]')).toHaveTextContent('M');
    expect(within(card).queryByRole('img')).toBeNull();
  });

  it('is tinted with the topic’s colour and shows its emoji (appearance.md §4.2)', () => {
    const themed: CardTopic = {
      ...topic,
      appearance: { color: 'green', icon: { kind: 'emoji', value: '🌅' }, tags: [] },
    };
    const card = renderCard(runOf(), controlsOf(), themed);
    expect(card.style.getPropertyValue('--topic-tint')).toMatch(/^var\(--topic-green-tint, /);
    expect(card.style.getPropertyValue('--topic-tint-soft')).toMatch(/^var\(--topic-green-soft, /);
    expect(card).toHaveTextContent('🌅');
    expect(cardTint(themed).card).toBe('border-topic-tint/45 bg-topic-tint-soft');
  });

  it('resuming (a queued reopen, not acked): "Resuming…" in place of the buttons until the ack', () => {
    const card = renderCard(runOf(), controlsOf(), topic, true);
    expect(within(card).getByTestId('card-resuming')).toHaveTextContent('Resuming…');
    expect(within(card).getByTestId('card-state')).toHaveTextContent('Resuming');
    expect(rowOf(card)).toEqual([]);
    // The clocks still run, and the card still opens the run panel.
    expect(within(card).getByTestId('card-total')).toHaveTextContent(/1:0\d/);
    expect(within(card).getByRole('link', { name: 'Morning' })).toBeInTheDocument();
  });

  it('isResuming reads the local view’s "resuming" projection (timers2.md §5.3)', () => {
    expect(isResuming(runOf())).toBe(false);
    expect(isResuming({ ...runOf(), resuming: true })).toBe(true);
  });
});

describe('the Resuming card on the topics page (§3.3, §6.3; timers2.md §5.3)', () => {
  let h: Harness | null = null;
  /** The harness's fake server (the test has rendered the app). */
  const server = () => {
    if (!h) throw new Error('no harness');
    return h.server;
  };
  afterEach(async () => {
    await h?.teardown();
    h = null;
  });

  it('a tile’s Resume, not acked yet: "Resuming…" and no controls row, then the open layout on the ack', async () => {
    let hold = true;
    h = renderRunApp('/', lapTopic(), (s) => seedStopped(s, 114_000, 10_000));
    server().override = (body) =>
      body.type === 'reopen' && hold ? new Response('{}', { status: 503 }) : undefined;
    const user = userEvent.setup();
    await user.click(await screen.findByTestId('run-reopen'));

    const card = await screen.findByTestId('active-card');
    await waitFor(() =>
      expect(within(card).getByTestId('card-resuming')).toHaveTextContent('Resuming…'),
    );
    expect(
      within(card)
        .getAllByRole('button')
        .map((b) => b.dataset.testid),
    ).toEqual(['card-menu']);
    expect(screen.queryByTestId('run-reopen')).toBeNull();

    hold = false;
    const item = (await outbox.list()).find((i) => i.status === 'pending');
    await outbox.retry(item?.id ?? '');
    expect(await screen.findByTestId('card-primary')).toBeInTheDocument();
    expect(screen.getByTestId('card-stop')).toBeInTheDocument();
    expect(screen.getByTestId('card-state')).toHaveTextContent('Running');
    expect(screen.queryByTestId('card-resuming')).toBeNull();
  });

  it('the card’s stop toast offers Resume, aimed at that stop', async () => {
    h = renderRunApp('/', lapTopic());
    const user = userEvent.setup();
    await user.click(await screen.findByRole('button', { name: 'Start Morning' }));
    await user.click(await screen.findByTestId('card-stop'));
    const saved = await screen.findByText(/^Saved Morning: \d+:\d\d$/);
    await waitFor(() => expect(server().events()).toHaveLength(2));
    const stop = server().events()[1];
    await user.click(
      within(saved.closest<HTMLElement>('[role]') ?? saved).getByRole('button', { name: 'Resume' }),
    );
    await waitFor(() => expect(reopens(server())).toHaveLength(1), { timeout: 4000 });
    expect(reopens(server())[0]?.target).toBe(stop?.id);
    expect(await screen.findByTestId('active-card')).toBeInTheDocument();
  });
});

describe('the topic’s pages while its run is open (active-surfaces.md §3.2, §6.2)', () => {
  let h: Harness | null = null;
  afterEach(async () => {
    await h?.teardown();
    h = null;
  });

  /** Morning started from its tile: its "Active now" card is up. */
  async function started() {
    h = renderRunApp('/', lapTopic());
    const user = userEvent.setup();
    await user.click(await screen.findByRole('button', { name: 'Start Morning' }));
    expect(await screen.findByTestId('active-card')).toBeInTheDocument();
    return user;
  }

  /** Opens the `menu` "…" and follows its `page` link. */
  async function follow(user: ReturnType<typeof userEvent.setup>, menu: string, page: string) {
    await user.click(await screen.findByTestId(menu));
    await user.click(await screen.findByTestId(`${menu}-${page}`));
  }

  it.each([
    ['entries', '/t/morning/entries', 'Topic entries'],
    ['stats', '/t/morning', 'Topic overview'],
    ['edit', '/t/morning/edit', 'Topic builder'],
    ['settings', '/t/morning/settings', 'Topic settings'],
  ])('the card’s "…" opens the topic’s %s', async (page, path, text) => {
    const user = await started();
    await follow(user, 'card-menu', page);
    await waitFor(() =>
      expect(screen.getByTestId('where')).toHaveTextContent(new RegExp(`^${path}$`)),
    );
    expect(await screen.findByText(text)).toBeInTheDocument();
  });

  it('the run panel’s "…" opens the topic’s entries and settings too', async () => {
    const user = await started();
    // The card itself still opens the run panel.
    await user.click(screen.getByRole('link', { name: 'Morning' }));
    await waitFor(() =>
      expect(screen.getByTestId('where')).toHaveTextContent(/^\/t\/morning\/record$/),
    );
    expect(await screen.findByTestId('run-stop')).toBeInTheDocument();
    await follow(user, 'run-topic-menu', 'entries');
    await waitFor(() =>
      expect(screen.getByTestId('where')).toHaveTextContent(/^\/t\/morning\/entries$/),
    );
    expect(await screen.findByText('Topic entries')).toBeInTheDocument();
  });

  it('the run panel’s "…" reaches the settings', async () => {
    const user = await started();
    await user.click(screen.getByRole('link', { name: 'Morning' }));
    expect(await screen.findByTestId('run-stop')).toBeInTheDocument();
    await follow(user, 'run-topic-menu', 'settings');
    await waitFor(() =>
      expect(screen.getByTestId('where')).toHaveTextContent(/^\/t\/morning\/settings$/),
    );
  });
});
