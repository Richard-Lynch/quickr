/**
 * The entry detail's actions harness (content-display.md §3.2, lap-move.md §4.3): the entry
 * page for a stopped run on the fake run server, with the page's own outbox flushing as in the
 * app, shared by `EntryEditPage.test.tsx` (Remove, Resume run) and `TimingSection.test.tsx`
 * (Move).
 */
import 'fake-indexeddb/auto';

import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { cleanup, render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { createMemoryRouter, Outlet, RouterProvider } from 'react-router';
import { vi } from 'vitest';

import { connectOutboxEffects } from '../api/outboxEffects';
import { clearRunMarkers } from '../api/runs';
import type { EntryOut, RunEventIn, TopicDetail, TopicVersionOut } from '../client';
import { client } from '../client/client.gen';
import { setRunTapCooldown, RUN_TAP_COOLDOWN_MS } from '../components/runs/useRunActions';
import { ToastProvider } from '../components/ui/Toast';
import { outbox, refreshOutboxSnapshot, startOutbox } from '../lib/outbox/client';
import { isRunEvent } from '../lib/outbox/kinds';
import { memoryAckedStore, setAckedStore } from '../lib/runs/acked';
import { formatInstant } from '../lib/runs/instant';
import { clearRunNotices, memoryNoticeStore, setNoticeStore } from '../lib/runs/notices';
import { resetServerOffset } from '../lib/runs/serverClock';
import { EntryEditPage } from '../pages/topic/EntryEditPage';
import { fakeRunServer, type FakeRunServer } from './fakeRunServer';
import { normalTimer } from './timer';

export const topic: TopicDetail = {
  id: '6f1c0000-0000-4000-8000-000000000001',
  slug: 'routine',
  name: 'Routine',
  description: '',
  status: 'active',
  current_version: 1,
  revision: 1,
  question_count: 0,
  entry_count: 1,
  last_captured_at: null,
  created_at: '2026-10-01T00:00:00Z',
  updated_at: '2026-10-01T00:00:00Z',
  archived_at: null,
  schedule: null,
  schedule_updated_at: null,
  due: null,
  timer: null,
  last_entry: null,
  appearance: { color: null, icon: null, tags: [] }, // T2-M3
  questions: [],
};

export const version: TopicVersionOut = {
  version: 1,
  questions: [],
  timer: { steps: [], laps: [], variables: [] },
  change_note: '',
  created_at: '2026-10-01T00:00:00Z',
  entry_count: 1,
};

export const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

export const RUN = '6f1c0000-0000-4000-8000-0000000000b1';
/** Event ids of the seeded run, `…c<n>`. */
export const evt = (n: number) => `6f1c0000-0000-4000-8000-0000000000c${String(n)}`;

/** A topic with the `tiktok` lap types (Run, Rest) and, with `steps`, a Warm-up step first. */
export function lapFixture(steps = false) {
  const timer = normalTimer({
    steps: steps ? [{ key: 'warmup', label: 'Warm-up' }] : [],
    laps: [
      { key: 'run', label: 'Run' },
      { key: 'rest', label: 'Rest' },
    ],
  });
  const t: TopicDetail = { ...topic, slug: 'intervals', name: 'Intervals', timer };
  const v: TopicVersionOut = { ...version, timer };
  return { topic: t, versions: [v] };
}

export interface Tap {
  type: RunEventIn['type'];
  /** Seconds after the start. */
  s: number;
  seg?: number;
  pause_id?: string;
}

/**
 * The run `RUN`, stopped with its entry on the fake server: started `ago` ms before now, with
 * `taps` (ids `evt(1)`, `evt(2)`, …) then a stop (`evt(9)`) at `stopS` seconds.
 */
export function seedStopped(server: FakeRunServer, taps: Tap[], stopS: number, ago = 10 * 60_000) {
  const t0 = Date.now() - ago;
  const at = (s: number) => formatInstant(t0 + s * 1000);
  server.record(RUN, { id: RUN, type: 'start', at: at(0), topic_id: topic.id, version: 1 });
  taps.forEach((t, i) => {
    const { s: sec, ...rest } = t;
    server.record(RUN, { id: evt(i + 1), at: at(sec), ...rest });
  });
  server.record(RUN, { id: evt(9), type: 'stop', at: at(stopS) });
}

/** Run, Rest, Run laps (taps at 30 s and 60 s) with a pause in the second lap. */
export const LAPS_AND_PAUSE: Tap[] = [
  { type: 'lap', s: 30, seg: 0 },
  { type: 'pause', s: 40 },
  { type: 'resume', s: 50, pause_id: evt(2) },
  { type: 'lap', s: 60, seg: 1 },
];

export interface Actions {
  server: FakeRunServer;
  user: ReturnType<typeof userEvent.setup>;
  section: () => Promise<HTMLElement>;
}

let teardown: (() => Promise<void>) | null = null;

/** Tear down the last `renderActions` (call from `afterEach`). */
export async function teardownActions(): Promise<void> {
  await teardown?.();
  teardown = null;
}

/**
 * The entry page for `RUN` against the fake run server (its `getEntry` serves the stored
 * entry), with the page's outbox flushing on its own as in the app. `offline`: the device is
 * offline (`navigator.onLine` false, and a run event would meet a network error), so run
 * events stay queued.
 */
export function renderActions(
  fixture: { topic: TopicDetail; versions: TopicVersionOut[] },
  seed: (server: FakeRunServer) => void,
  opts: {
    offline?: boolean;
    /** Online (the run's events are fetched), but run events fail to send, so they stay queued. */
    sendsFail?: boolean;
    patch?: (e: EntryOut) => EntryOut;
  } = {},
): Actions {
  client.setConfig({ baseUrl: 'http://quickr.test' });
  const server = fakeRunServer(fixture.topic, fixture.versions);
  seed(server);
  if (opts.patch) server.entries = server.entries.map(opts.patch);
  const base = server.fetch;
  vi.stubGlobal(
    'fetch',
    vi.fn((input: RequestInfo | URL, init?: RequestInit) => {
      const url = input instanceof Request ? input.url : String(input);
      const method = init?.method ?? (input instanceof Request ? input.method : 'GET');
      const path = new URL(url, 'http://quickr.test').pathname;
      if ((opts.offline || opts.sendsFail) && path.startsWith('/api/v1/runs/') && method === 'POST')
        return Promise.reject(new TypeError('Failed to fetch'));
      const one = /^\/api\/v1\/entries\/([^/]+)$/.exec(path);
      if (one && method === 'GET') {
        const e = server.entries.find((x) => x.id === one[1]);
        return Promise.resolve(e ? json(200, e) : json(404, { code: 'not_found', errors: [] }));
      }
      return base(input, init);
    }),
  );
  Element.prototype.scrollIntoView = () => undefined;
  // Offline as the app sees it: nothing is flushed, so no send is in flight at teardown.
  const onLine = vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(!opts.offline);
  setAckedStore(memoryAckedStore());
  setNoticeStore(memoryNoticeStore());
  setRunTapCooldown(0);
  const qc = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const disconnect = connectOutboxEffects(qc, outbox);
  const stop = startOutbox();
  const router = createMemoryRouter(
    [
      {
        path: '/t/:ref',
        element: <Outlet context={{ topic: fixture.topic }} />,
        children: [
          { path: 'entries/:entryId', element: <EntryEditPage /> },
          { path: 'entries', element: <p>entries page</p> },
          { path: 'record', element: <p>run panel</p> },
        ],
      },
    ],
    { initialEntries: [`/t/${fixture.topic.slug}/entries/${RUN}`] },
  );
  render(
    <QueryClientProvider client={qc}>
      <ToastProvider>
        <RouterProvider router={router} />
      </ToastProvider>
    </QueryClientProvider>,
  );
  teardown = async () => {
    cleanup();
    client.setConfig({ baseUrl: '' });
    vi.unstubAllGlobals();
    stop();
    onLine.mockRestore();
    disconnect();
    qc.clear();
    await outbox.clear();
    await refreshOutboxSnapshot();
    setAckedStore(memoryAckedStore());
    clearRunMarkers();
    clearRunNotices();
    setRunTapCooldown(RUN_TAP_COOLDOWN_MS);
    resetServerOffset();
  };
  return {
    server,
    user: userEvent.setup(),
    section: () => screen.findByRole('region', { name: 'Timing' }),
  };
}

export const stored = (server: FakeRunServer) => {
  const e = server.entries.find((x) => x.id === RUN);
  if (!e?.timing) throw new Error('no entry');
  return { ...e, timing: e.timing };
};

/** The run events this device has queued, oldest first. */
export async function queuedEvents() {
  return (await outbox.list()).filter(isRunEvent).map((i) => i.payload.event);
}

export async function confirmRemove(a: Actions, name: string) {
  await a.user.click(within(await a.section()).getByRole('button', { name }));
  const sheet = await screen.findByRole('dialog');
  await a.user.click(within(sheet).getByRole('button', { name: 'Remove' }));
}
