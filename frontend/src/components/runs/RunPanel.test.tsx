/**
 * "Lap earlier…" on the run panel (lap-move.md §2, §4.2, §5.2): from the More sheet it sends
 * a `lap` with the chosen `at` and the open segment's `seg`; a 500 ms press on the primary
 * opens the sheet and never also taps; and a backdated lap records its new segment's past
 * alerts as fired, so the 30 s catch-up doesn't fire them late. Against the fake server, with
 * the app's routes (`renderRunApp`).
 */
import { act, fireEvent, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, describe, expect, it } from 'vitest';

import { runsQueryKey } from '../../api/runs';
import { formatInstant } from '../../lib/runs/instant';
import { normalTimer } from '../../test/timer';
import { renderRunApp, RUN_ID, seedRun, STEPS3, timedTopic, type Harness } from '../../test/runUi';
import { clockTime } from './AdjustTimeSheet';
import { firedAlertKeys, resetFiredAlerts } from './RunAlerts';
import { LONG_PRESS_MS } from './useLongPress';

let h: Harness | null = null;

afterEach(async () => {
  await h?.teardown();
  h = null;
  resetFiredAlerts();
});

const S = 1000;

/** A lap topic (no steps, no questions): "Run" laps, then "Rest" with two alerts. */
function lapTopic() {
  const fixture = timedTopic({ steps: [], questions: [] });
  const timer = normalTimer({
    steps: [],
    laps: [
      { key: 'run', label: 'Run', alerts: [] },
      {
        key: 'rest',
        label: 'Rest',
        alerts: [
          { key: 'half', label: 'Half way', at: '30s', at_ms: 30 * S },
          { key: 'done', label: 'Done', at: '90s', at_ms: 90 * S },
        ],
      },
    ],
  });
  fixture.topic.timer = timer;
  for (const v of fixture.versions) v.timer = timer;
  return fixture;
}

async function sent(hh: Harness, n: number) {
  await waitFor(() => expect(hh.server.events()).toHaveLength(n), { timeout: 4000 });
}

/** The panel, with its context known (the primary is enabled). */
async function panel() {
  const primary = await screen.findByTestId('run-primary');
  await waitFor(() => expect(primary).toBeEnabled());
  return primary;
}

describe('Lap earlier… on the run panel', () => {
  it('from More: sends `lap` with the chosen `at` and `seg`, and the new lap shows 0:30', async () => {
    // Started a minute ago, lapped 10 s in: Lap 2 (seg 1) is open, 50 s old.
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s, [{ type: 'lap', s: 10, seg: 0 }]),
    );
    const user = userEvent.setup();
    await panel();
    await user.click(screen.getByRole('button', { name: 'More' }));
    const list = await screen.findByRole('list', { name: 'More run actions' });
    expect(within(list).getByTestId('run-pause-at')).toHaveTextContent('Pause earlier…');
    const opened = Date.now();
    await user.click(within(list).getByTestId('run-lap-at'));
    const sheet = await screen.findByTestId('adjust-time');
    expect(screen.getByRole('dialog', { name: 'Lap earlier…' })).toHaveTextContent('Start Lap 3');
    expect(within(sheet).getByTestId('adjust-confirm')).toBeDisabled();
    await user.click(within(sheet).getByTestId('adjust-step--30'));
    expect(within(sheet).getByTestId('adjust-time-value')).toHaveTextContent(/^30 s ago · /);
    expect(within(sheet).getByTestId('adjust-time-preview')).toHaveTextContent(
      /^Lap 2 would be 0:(19|20) → Lap 3 0:30$/,
    );
    await user.click(within(sheet).getByTestId('adjust-confirm'));
    await sent(h, 1);
    const lap = h.server.events()[0];
    expect(lap).toMatchObject({ type: 'lap', seg: 1 });
    const at = Date.parse(lap?.at ?? '');
    // The anchor is the stamp at open (server clock = device clock here), minus 30 s exactly.
    expect(at).toBeGreaterThanOrEqual(opened - 30 * S - 50);
    expect(at).toBeLessThanOrEqual(Date.now() - 30 * S);
    expect(formatInstant(at)).toBe(lap?.at);
    await waitFor(() => expect(screen.queryByTestId('adjust-time')).toBeNull());
    expect(await screen.findByTestId('segment-label')).toHaveTextContent('Lap 3');
    // The ticker reads at most a second late: 0:30 within a second.
    await waitFor(() =>
      expect(screen.getByTestId('run-clock-segment')).toHaveTextContent(/^0:3\d$/),
    );
  });

  it('a long press on the primary opens the sheet and doesn’t tap; a short tap still laps', async () => {
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s),
    );
    const primary = await panel();
    expect(primary).toHaveAccessibleName('Lap');
    // The context menu (a touch screen's long-press callout) is suppressed on the button.
    expect(fireEvent.contextMenu(primary)).toBe(false);

    fireEvent.pointerDown(primary, { button: 0, clientX: 10, clientY: 10 });
    await act(() => new Promise((r) => setTimeout(r, LONG_PRESS_MS + 100)));
    fireEvent.pointerUp(primary);
    fireEvent.click(primary);
    expect(await screen.findByTestId('adjust-time')).toBeInTheDocument();
    expect(screen.getByRole('dialog', { name: 'Lap earlier…' })).toBeInTheDocument();
    // Give a stray tap time to reach the server: none does.
    await act(() => new Promise((r) => setTimeout(r, 300)));
    expect(h.server.events()).toEqual([]);
    fireEvent.click(screen.getByTestId('adjust-cancel'));
    await waitFor(() => expect(screen.queryByTestId('adjust-time')).toBeNull());

    // A short press is a plain Lap.
    fireEvent.pointerDown(primary, { button: 0, clientX: 10, clientY: 10 });
    fireEvent.pointerUp(primary);
    fireEvent.click(primary);
    await sent(h, 1);
    expect(h.server.events()[0]).toMatchObject({ type: 'lap', seg: 0 });
    expect(screen.queryByTestId('adjust-time')).toBeNull();
  });

  it('a long press on Pause opens "Pause earlier…", which sends `pause` with no seg', async () => {
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s),
    );
    await panel();
    const pause = screen.getByTestId('run-pause');
    fireEvent.pointerDown(pause, { button: 0, clientX: 10, clientY: 10 });
    await act(() => new Promise((r) => setTimeout(r, LONG_PRESS_MS + 100)));
    fireEvent.pointerUp(pause);
    fireEvent.click(pause);
    const user = userEvent.setup();
    const sheet = await screen.findByTestId('adjust-time');
    expect(screen.getByRole('dialog', { name: 'Pause earlier…' })).toBeInTheDocument();
    await user.click(within(sheet).getByTestId('adjust-step--10'));
    await user.click(within(sheet).getByTestId('adjust-confirm'));
    await sent(h, 1);
    const ev = h.server.events()[0];
    expect(ev?.type).toBe('pause');
    expect(ev?.seg ?? null).toBeNull();
    expect(await screen.findByRole('button', { name: 'Resume' })).toBeInTheDocument();
  });

  it('records the new segment’s past alerts as fired: none fires late', async () => {
    // Run 1 open for a minute. Lap earlier… 40 s: Rest 1 opens 40 s ago, so its "Half way"
    // (30 s) is 10 s past, inside the 30 s catch-up, and "Done" (90 s) is still to come.
    h = renderRunApp('/t/morning/record', lapTopic(), (s) => seedRun(s));
    const user = userEvent.setup();
    const primary = await panel();
    expect(primary).toHaveAccessibleName('Lap, then Rest');
    await user.click(screen.getByRole('button', { name: 'More' }));
    await user.click(await screen.findByTestId('run-lap-at'));
    const sheet = await screen.findByTestId('adjust-time');
    expect(screen.getByRole('dialog', { name: 'Lap earlier…' })).toHaveTextContent('Start Rest 1');
    await user.click(within(sheet).getByTestId('adjust-step--30'));
    await user.click(within(sheet).getByTestId('adjust-step--10'));
    await user.click(within(sheet).getByTestId('adjust-confirm'));
    await sent(h, 1);
    const lap = h.server.events()[0];
    expect(lap).toMatchObject({ type: 'lap', seg: 0 });
    // Keyed by the new segment's opener, the lap (lap-move.md §3.6).
    const opener = (lap?.id ?? '').toLowerCase();
    const keys = firedAlertKeys();
    expect(keys.has(`${RUN_ID}.${opener}.half`)).toBe(true);
    expect(keys.has(`${RUN_ID}.${opener}.done`)).toBe(false);
    expect(await screen.findByTestId('segment-label')).toHaveTextContent('Rest 1');
    // The scheduler has seen the new segment (its alert line names the next one), and the
    // past alert didn't fire.
    await screen.findByTestId('alert-line');
    await act(() => new Promise((r) => setTimeout(r, 300)));
    expect(screen.queryByText('Half way · Rest 1')).toBeNull();
  });

  it('the sheet closes when the run is stopped elsewhere, and nothing is sent', async () => {
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s),
    );
    const hh = h;
    const user = userEvent.setup();
    await panel();
    await user.click(screen.getByRole('button', { name: 'More' }));
    await user.click(await screen.findByTestId('run-lap-at'));
    await screen.findByTestId('adjust-time');
    hh.server.record(RUN_ID, {
      id: '0b5e0000-0000-4000-8000-0000000002ff',
      type: 'stop',
      at: new Date().toISOString(),
    });
    await act(() => hh.qc.invalidateQueries({ queryKey: runsQueryKey() }));
    await waitFor(() => expect(screen.queryByTestId('adjust-time')).toBeNull());
    expect(hh.server.events()).toEqual([]);
  });

  it('More shows "Nothing to backdate yet" when the range is empty', async () => {
    // A lap stamped in the future (another device's skewed clock) empties the range.
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s, [{ type: 'lap', s: 120, seg: 0 }]),
    );
    const user = userEvent.setup();
    await panel();
    await user.click(screen.getByRole('button', { name: 'More' }));
    const item = await screen.findByTestId('run-lap-at');
    expect(item).toBeDisabled();
    expect(item).toHaveTextContent('Nothing to backdate yet');
  });
});

// MARK: - Moving a live boundary (lap-move.md §4.2, D5; §5.2 "a row tap opens the boundary sheet")

/** The seeded event ids of `seedRun`: the i-th tap is `…01<ii>`. */
const tapId = (i: number) => `0b5e0000-0000-4000-8000-0000000001${String(i).padStart(2, '0')}`;

/** The stored instant of event `id` of the seeded run, epoch ms. */
function storedAt(hh: Harness, id: string): number {
  const e = hh.server.runs.get(RUN_ID)?.events.find((x) => x.id === id);
  if (!e) throw new Error(`no event ${id}`);
  return e.at;
}

/** Laps at 10 s and 30 s into a run started a minute ago: Lap 1 0:10, Lap 2 0:20, Lap 3 open. */
function lapped() {
  return renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
    seedRun(s, [
      { type: 'lap', s: 10, seg: 0 },
      { type: 'lap', s: 30, seg: 1 },
    ]),
  );
}

const durationOf = (row: HTMLElement) => /\d+:\d\d/.exec(row.textContent)?.[0];

describe('Moving a live boundary on the run panel', () => {
  it('a row tap opens the boundary sheet: "Lap 2 started at …" with Move… and Remove…', async () => {
    h = lapped();
    const user = userEvent.setup();
    await panel();
    const row = await screen.findByTestId('run-row-1');
    // A button (navigation), with the row's own text.
    expect(row.tagName).toBe('BUTTON');
    expect(row).toHaveTextContent('Lap 2');
    // The run's start isn't movable and the first lap can't be removed: not a button.
    expect(screen.getByTestId('run-row-0').tagName).toBe('LI');
    await user.click(row);
    const sheet = await screen.findByRole('dialog', { name: /^Lap 2 started at \d\d:\d\d:\d\d$/ });
    expect(within(sheet).getByTestId('run-boundary-move')).toHaveTextContent('Move…');
    expect(within(sheet).getByTestId('run-boundary-remove')).toHaveTextContent('Remove this lap…');
    expect(h.server.events()).toEqual([]);
  });

  it('Move sends `move` naming the lap, with the chosen `to`; the table shows it at once', async () => {
    h = lapped();
    const user = userEvent.setup();
    await panel();
    const lapAt = storedAt(h, tapId(0));
    await user.click(await screen.findByTestId('run-row-1'));
    await user.click(await screen.findByTestId('run-boundary-move'));
    const sheet = await screen.findByTestId('adjust-time');
    expect(screen.getByRole('dialog', { name: 'Move the start of Lap 2' })).toBeInTheDocument();
    expect(within(sheet).getByTestId('adjust-time-value')).toHaveTextContent(/^0:00 · /);
    expect(within(sheet).getByTestId('adjust-confirm')).toBeDisabled();
    await user.click(within(sheet).getByTestId('adjust-step--5'));
    expect(within(sheet).getByTestId('adjust-time-value')).toHaveTextContent(/^−0:05 · /);
    expect(within(sheet).getByTestId('adjust-time-preview')).toHaveTextContent(
      'Lap 1 0:05 → Lap 2 0:25',
    );
    expect(within(sheet).getByTestId('adjust-confirm')).toHaveTextContent(
      `Move to ${clockTime(lapAt - 5 * S)}`,
    );
    await user.click(within(sheet).getByTestId('adjust-confirm'));
    await sent(h, 1);
    const move = h.server.events()[0];
    expect(move).toMatchObject({ type: 'move', target: tapId(0) });
    expect(Date.parse(move?.to ?? '')).toBe(lapAt - 5 * S);
    await waitFor(() => expect(screen.queryByTestId('adjust-time')).toBeNull());
    expect(durationOf(screen.getByTestId('run-row-0'))).toBe('0:05');
    expect(durationOf(screen.getByTestId('run-row-1'))).toBe('0:25');
  });

  it('the open segment’s row moves its start: "Started late?", and no Remove', async () => {
    h = lapped();
    const user = userEvent.setup();
    await panel();
    const openAt = storedAt(h, tapId(1));
    await user.click(await screen.findByTestId('run-row-2'));
    const sheet = await screen.findByRole('dialog', { name: /^Lap 3 started at / });
    expect(sheet).toHaveTextContent('Started late? Move the start of Lap 3.');
    expect(within(sheet).queryByTestId('run-boundary-remove')).toBeNull();
    await user.click(within(sheet).getByTestId('run-boundary-move'));
    const adjust = await screen.findByTestId('adjust-time');
    await user.click(within(adjust).getByTestId('adjust-step-+10'));
    await user.click(within(adjust).getByTestId('adjust-confirm'));
    await sent(h, 1);
    expect(h.server.events()[0]).toMatchObject({ type: 'move', target: tapId(1) });
    expect(Date.parse(h.server.events()[0]?.to ?? '')).toBe(openAt + 10 * S);
    await waitFor(() => expect(durationOf(screen.getByTestId('run-row-1'))).toBe('0:30'));
  });

  it('live Remove… confirms, then sends `remove` naming the lap', async () => {
    h = lapped();
    const user = userEvent.setup();
    await panel();
    await user.click(await screen.findByTestId('run-row-1'));
    await user.click(await screen.findByTestId('run-boundary-remove'));
    const confirm = await screen.findByRole('dialog', { name: 'Remove this lap?' });
    expect(confirm).toHaveTextContent('Its time joins the previous segment.');
    await user.click(within(confirm).getByRole('button', { name: 'Remove' }));
    await sent(h, 1);
    expect(h.server.events()[0]).toMatchObject({ type: 'remove', target: tapId(0) });
    await waitFor(() => expect(screen.queryByTestId('run-row-2')).toBeNull());
  });

  it('a pause row offers its start and end (each movable) and Remove; Move end sends the resume', async () => {
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s, [
        { type: 'lap', s: 10, seg: 0 },
        { type: 'pause', s: 20 },
        { type: 'resume', s: 30, pause_id: tapId(1) },
      ]),
    );
    const user = userEvent.setup();
    await panel();
    const row = await screen.findByTestId('run-pause-row-0');
    expect(row).toHaveTextContent('Paused');
    expect(durationOf(row)).toBe('0:10');
    // In time order: after Lap 2's row, the segment it fell in.
    const rows = within(screen.getByRole('list', { name: 'Steps' })).getAllByRole('listitem');
    expect(rows.map((r) => r.textContent.split(',')[0]?.replace(/\d+:\d\d/, ''))).toEqual([
      'Lap 1',
      'Lap 2',
      'Paused',
    ]);
    await user.click(row);
    const sheet = await screen.findByRole('dialog', { name: /^Paused \d\d:\d\d:\d\d–/ });
    expect(within(sheet).getByTestId('run-boundary-move-start')).toBeInTheDocument();
    expect(within(sheet).getByTestId('run-boundary-remove')).toHaveTextContent(
      'Remove this pause…',
    );
    await user.click(within(sheet).getByTestId('run-boundary-move-end'));
    const adjust = await screen.findByTestId('adjust-time');
    await user.click(within(adjust).getByTestId('adjust-step--5'));
    expect(within(adjust).getByTestId('adjust-time-preview')).toHaveTextContent('Paused 0:05');
    await user.click(within(adjust).getByTestId('adjust-confirm'));
    await sent(h, 1);
    expect(h.server.events()[0]).toMatchObject({ type: 'move', target: tapId(2) });
    expect(Date.parse(h.server.events()[0]?.to ?? '')).toBe(storedAt(h, tapId(2)) - 5 * S);
  });

  it('a pause sits under the segment it fell in, also when a lap came between two steps', async () => {
    // Shower, then Lap 1 (a lap during the steps), then Breakfast, paused 25–28 s in it: the
    // checklist shows the steps before the laps, so the pause goes under Breakfast's row.
    h = renderRunApp('/t/morning/record', timedTopic({ steps: STEPS3, questions: [] }), (s) =>
      seedRun(s, [
        { type: 'lap', s: 10, seg: 0 },
        { type: 'next', s: 20, seg: 1 },
        { type: 'pause', s: 25 },
        { type: 'resume', s: 28, pause_id: tapId(2) },
      ]),
    );
    await panel();
    await screen.findByTestId('run-pause-row-0');
    const rows = within(screen.getByRole('list', { name: 'Steps' })).getAllByRole('listitem');
    expect(rows.map((r) => r.textContent.split(',')[0]?.replace(/\d+:\d\d/, ''))).toEqual([
      'Shower',
      'Breakfast',
      'Paused',
      'Teeth',
      'Lap 1',
    ]);
  });

  it('the open pause’s row moves its start only', async () => {
    h = renderRunApp('/t/morning/record', timedTopic({ steps: [], questions: [] }), (s) =>
      seedRun(s, [{ type: 'pause', s: 40 }]),
    );
    const user = userEvent.setup();
    await screen.findByTestId('run-resume');
    await user.click(await screen.findByTestId('run-pause-row-open'));
    const sheet = await screen.findByRole('dialog', { name: /^Paused since / });
    expect(within(sheet).getByTestId('run-boundary-move-start')).toBeInTheDocument();
    expect(within(sheet).queryByTestId('run-boundary-move-end')).toBeNull();
    expect(within(sheet).queryByTestId('run-boundary-remove')).toBeNull();
  });
});
