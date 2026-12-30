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
import { renderRunApp, RUN_ID, seedRun, timedTopic, type Harness } from '../../test/runUi';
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
