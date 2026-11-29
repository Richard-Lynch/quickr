/**
 * Move on the entry detail (lap-move.md §4.3, §3.5, §5.2): each segment row but the first,
 * and each pause row with a movable edge, opens the adjust-time sheet over that boundary's
 * window (a local fold of the run's fetched events) and sends `move`; a pause first asks
 * "Move start" / "Move end", each only when that edge is movable; Move is disabled offline
 * without the events ("Connect to move times."); and Edit all times holds back while a move
 * is queued. Against the fake run server, with the page's own outbox (`test/entryActions`).
 */
import { screen, waitFor, within } from '@testing-library/react';
import { afterEach, describe, expect, it } from 'vitest';

import type { FakeRunServer } from '../../test/fakeRunServer';
import {
  evt,
  lapFixture,
  LAPS_AND_PAUSE,
  queuedEvents,
  renderActions,
  RUN,
  seedStopped,
  stored,
  teardownActions,
  type Actions,
} from '../../test/entryActions';

afterEach(async () => {
  await teardownActions();
});

const S = 1000;

/** The stored instant of event `id` of the run, epoch ms. */
function storedAt(server: FakeRunServer, id: string): number {
  const e = server.runs.get(RUN)?.events.find((x) => x.id === id);
  if (!e) throw new Error(`no event ${id}`);
  return e.at;
}

/** The section once Move is offered on `testId` (the run's events fetched). */
async function moveButton(a: Actions, testId: string) {
  const section = await a.section();
  const button = await within(section).findByTestId(testId);
  await waitFor(() => expect(button).toBeEnabled());
  return { section, button };
}

const duration = (section: HTMLElement, i: number) =>
  /\d+:\d\d$/.exec(
    within(section).getByTestId(`entry.timing.segment.${String(i)}`).textContent,
  )?.[0];

describe('TimingSection Move', () => {
  it('a segment: sends `move` naming segments[i].event_id with the chosen `to`', async () => {
    const a = renderActions(lapFixture(), (s) => seedStopped(s, LAPS_AND_PAUSE, 90));
    const { section, button } = await moveButton(a, 'entry-timing-move-1');
    // Never the first segment (the run's start).
    expect(within(section).queryByTestId('entry-timing-move-0')).toBeNull();
    expect(button).toHaveAccessibleName('Move Rest 1');
    expect(duration(section, 0)).toBe('0:30');
    const before = stored(a.server);
    await a.user.click(button);
    const sheet = await screen.findByTestId('adjust-time');
    expect(screen.getByRole('dialog', { name: 'Move the start of Rest 1' })).toBeInTheDocument();
    expect(within(sheet).getByTestId('adjust-confirm')).toBeDisabled();
    await a.user.click(within(sheet).getByTestId('adjust-step-+5'));
    expect(within(sheet).getByTestId('adjust-time-preview')).toHaveTextContent(
      'Run 1 0:35 → Rest 1 0:15',
    );
    await a.user.click(within(sheet).getByTestId('adjust-confirm'));
    await waitFor(() => expect(a.server.events()).toHaveLength(1));
    const sent = a.server.events()[0];
    expect(sent).toMatchObject({ type: 'move', target: evt(1) });
    expect(Date.parse(sent?.to ?? '')).toBe(storedAt(a.server, evt(1)) + 5 * S);
    // The ack's entry: the boundary moved, the run not edited (Resume run still offered).
    await waitFor(() => expect(duration(section, 0)).toBe('0:35'));
    const after = stored(a.server);
    expect(after.revision).toBe(before.revision + 1);
    expect(after.timing.edited).toBe(false);
    expect(within(section).queryByText('edited')).toBeNull();
  });

  it('a pause with both edges movable: "Move start" and "Move end"; Move end sends the resume', async () => {
    const a = renderActions(lapFixture(), (s) => seedStopped(s, LAPS_AND_PAUSE, 90));
    const { button } = await moveButton(a, 'entry-timing-pause-move-0');
    expect(button).toHaveAccessibleName('Move pause, 0:10');
    await a.user.click(button);
    const choice = await screen.findByRole('dialog', { name: 'Move this pause' });
    expect(within(choice).getByTestId('entry-timing-pause-move-start')).toHaveTextContent(
      'Move start',
    );
    await a.user.click(within(choice).getByTestId('entry-timing-pause-move-end'));
    const sheet = await screen.findByTestId('adjust-time');
    expect(screen.getByRole('dialog', { name: 'Move the pause’s end' })).toBeInTheDocument();
    await a.user.click(within(sheet).getByTestId('adjust-step--5'));
    expect(within(sheet).getByTestId('adjust-time-preview')).toHaveTextContent('Paused 0:05');
    await a.user.click(within(sheet).getByTestId('adjust-confirm'));
    await waitFor(() => expect(a.server.events()).toHaveLength(1));
    expect(a.server.events()[0]).toMatchObject({ type: 'move', target: evt(3) });
    expect(Date.parse(a.server.events()[0]?.to ?? '')).toBe(storedAt(a.server, evt(3)) - 5 * S);
  });

  it('a pause the stop ended offers only "Move start" (its end isn’t movable)', async () => {
    // Paused at 40 s, stopped at 60 s while paused: the pause's end is the stop's.
    const a = renderActions(lapFixture(), (s) =>
      seedStopped(
        s,
        [
          { type: 'lap', s: 30, seg: 0 },
          { type: 'pause', s: 40 },
        ],
        60,
      ),
    );
    const { button } = await moveButton(a, 'entry-timing-pause-move-0');
    await a.user.click(button);
    const choice = await screen.findByRole('dialog', { name: 'Move this pause' });
    expect(within(choice).getByTestId('entry-timing-pause-move-start')).toBeInTheDocument();
    expect(within(choice).queryByTestId('entry-timing-pause-move-end')).toBeNull();
    await a.user.click(within(choice).getByTestId('entry-timing-pause-move-start'));
    const sheet = await screen.findByTestId('adjust-time');
    await a.user.click(within(sheet).getByTestId('adjust-step--5'));
    await a.user.click(within(sheet).getByTestId('adjust-confirm'));
    await waitFor(() => expect(a.server.events()).toHaveLength(1));
    expect(a.server.events()[0]).toMatchObject({ type: 'move', target: evt(2) });
  });

  it('offline without the run’s events: Move is disabled, "Connect to move times."', async () => {
    const a = renderActions(lapFixture(), (s) => seedStopped(s, LAPS_AND_PAUSE, 90), {
      offline: true,
    });
    const section = await a.section();
    const move = await within(section).findByTestId('entry-timing-move-1');
    expect(move).toBeDisabled();
    expect(within(section).getByTestId('entry-timing-pause-move-0')).toBeDisabled();
    const why = within(section).getByTestId('entry-timing-move-why');
    expect(why).toHaveTextContent('Connect to move times.');
    expect(move).toHaveAccessibleDescription('Connect to move times.');
    // Remove is still offered (it needs no events).
    expect(within(section).getByTestId('entry.timing.remove.1')).toBeEnabled();
  });

  it('queued: the timing is re-projected with a pending mark, and Edit all times holds back', async () => {
    const a = renderActions(lapFixture(), (s) => seedStopped(s, LAPS_AND_PAUSE, 90), {
      sendsFail: true,
    });
    const { section, button } = await moveButton(a, 'entry-timing-move-1');
    expect(within(section).getByRole('button', { name: 'Edit all times…' })).toBeEnabled();
    await a.user.click(button);
    const sheet = await screen.findByTestId('adjust-time');
    await a.user.click(within(sheet).getByTestId('adjust-step--10'));
    await a.user.click(within(sheet).getByTestId('adjust-confirm'));
    await within(section).findByTestId('entry.timing.pending');
    expect(await queuedEvents()).toMatchObject([{ type: 'move', target: evt(1) }]);
    // The projection: Run 1 10 s shorter, Rest 1 10 s longer; nothing sent, no PATCH.
    await waitFor(() => expect(duration(section, 0)).toBe('0:20'));
    expect(within(section).getByRole('button', { name: 'Edit all times…' })).toBeDisabled();
    // Move waits too: the rows are a projection until the ack (§4.3, "pending").
    expect(within(section).getByTestId('entry-timing-move-1')).toBeDisabled();
    expect(within(section).getByTestId('entry-timing-move-1')).toHaveAccessibleDescription(
      'Waiting for a change to sync.',
    );
    expect(within(section).getByRole('button', { name: 'Edit all times…' })).toHaveAttribute(
      'title',
      'Waiting for a change to sync',
    );
    expect(a.server.events()).toEqual([]);
    expect(a.server.requests.filter((r) => r.method === 'PATCH')).toEqual([]);
  });

  it('an edited entry offers no Move', async () => {
    const a = renderActions(lapFixture(), (s) => seedStopped(s, LAPS_AND_PAUSE, 90), {
      patch: (e) => (e.timing ? { ...e, timing: { ...e.timing, edited: true } } : e),
    });
    const section = await a.section();
    await within(section).findByTestId('entry.timing.segment.2');
    expect(within(section).queryByTestId('entry-timing-move-1')).toBeNull();
    expect(within(section).queryByTestId('entry-timing-pause-move-0')).toBeNull();
  });
});
