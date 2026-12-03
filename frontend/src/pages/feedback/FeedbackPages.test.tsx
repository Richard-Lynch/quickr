/**
 * Settings ▸ Feedback (feedback.md §11, §14.2) against the fake server: the list asks only for
 * what its rows show, filters and pages through the cursor; the detail shows every section,
 * and Save sends only the changed triage fields, then refreshes.
 */
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { createMemoryRouter, RouterProvider } from 'react-router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { persistOptions } from '../../api/persist';
import type { FeedbackOut } from '../../client';
import { client } from '../../client/client.gen';
import { ToastProvider } from '../../components/ui/Toast';
import { fakeQuickrServer, type FakeQuickrServer } from '../../test/fakeQuickrServer';
import { FeedbackDetailPage } from './FeedbackDetailPage';
import { FeedbackListPage } from './FeedbackListPage';
import { sourceLabel } from './feedbackUi';

const SERVER = '0b9e0000-0000-4000-8000-0000000000aa';
const SHOT = '7f1c0000-0000-4000-8000-000000000001';
const CRASH = '7f1c0000-0000-4000-8000-000000000002';
const BARE = '7f1c0000-0000-4000-8000-000000000003';
const BASE = 'http://quickr.test';

const shotUrl = (id: string, i: number) => `/api/v1/feedback/${id}/screenshots/${String(i)}`;

function item(id: string, over: Partial<FeedbackOut> = {}): FeedbackOut {
  return {
    id,
    kind: 'screenshot',
    submitted_at: '2026-12-01T10:00:00Z',
    status: 'new',
    source: 'testflight',
    summary: 'The timer skips a lap',
    comment: { text: 'The timer skips a lap\n\nwhen I lock the phone.' },
    device: {
      model: 'iPhone17,1',
      family: 'IPHONE',
      platform: 'IOS',
      app_platform: 'IOS',
      os_version: '26.1',
      architecture: 'arm64e',
      locale: 'en-GB',
      time_zone: 'Europe/London',
      connection_type: 'WIFI',
      paired_apple_watch: null,
      battery_percent: 81,
      screen_width_pt: 402,
      screen_height_pt: 874,
      app_uptime_ms: 754_000,
      disk_bytes_available: 61_000_000_000,
      disk_bytes_total: 256_000_000_000,
    },
    build: { app_version: '0.4.5', build_number: '20261201.092155', bundle_id: 'com.x' },
    reporter: { email: 'tester@example.com', first_name: 'Sam', last_name: 'Tester' },
    triage: { note: null, issue_url: null, updated_at: '2026-12-01T10:00:00Z' },
    screenshots: [
      {
        index: 0,
        available: true,
        url: shotUrl(id, 0),
        width: 1206,
        height: 2622,
        content_type: 'image/png',
        byte_size: 1000,
        error: null,
      },
      {
        index: 1,
        available: false,
        url: null,
        width: 1206,
        height: 2622,
        content_type: null,
        byte_size: null,
        error: 'too_large',
      },
    ],
    crash_log: null,
    ingest: {
      source_id: `asc-${id}`,
      received_at: '2026-12-01T10:00:05Z',
      ingest_state: 'complete',
      ingest_error: null,
      webhook_event_id: null,
    },
    source_data: { secret: true },
    ...over,
  };
}

const crash = item(CRASH, {
  kind: 'crash',
  submitted_at: '2026-11-30T09:00:00Z',
  status: 'triaged',
  summary: '',
  comment: { text: null },
  screenshots: [],
  crash_log: { text: 'Thread 0 Crashed:\n0 trackR 0x1', truncated: true },
});

let server: FakeQuickrServer;
let qc: QueryClient;

/** `staleTime: Infinity` makes a refetch prove an invalidation (a remount alone won't refetch). */
function renderAt(path: string, staleTime = 0) {
  const router = createMemoryRouter(
    [
      { path: '/settings/feedback', element: <FeedbackListPage /> },
      { path: '/settings/feedback/:id', element: <FeedbackDetailPage /> },
    ],
    { initialEntries: [path] },
  );
  qc = new QueryClient({ defaultOptions: { queries: { retry: false, staleTime } } });
  render(
    <QueryClientProvider client={qc}>
      <ToastProvider>
        <RouterProvider router={router} />
      </ToastProvider>
    </QueryClientProvider>,
  );
  return router;
}

const gets = (pathname: string) =>
  server.requests
    .filter((r) => r.method === 'GET' && new URL(r.url).pathname === pathname)
    .map((r) => new URL(r.url).searchParams);

const lastList = () => gets('/api/v1/feedback').at(-1);

beforeEach(() => {
  server = fakeQuickrServer(SERVER, []);
  server.feedback = [item(SHOT), crash];
  vi.stubGlobal('fetch', server.fetch);
  client.setConfig({ baseUrl: BASE });
});

afterEach(() => {
  client.setConfig({ baseUrl: '' });
  vi.unstubAllGlobals();
});

describe('feedback list', () => {
  it('renders the basics and thumbnails, asking only for build, device and screenshots', async () => {
    renderAt('/settings/feedback');
    const rows = await screen.findAllByRole('listitem');
    expect(rows).toHaveLength(2);

    const params = lastList();
    expect(params?.getAll('include')).toEqual(['build', 'device', 'screenshots']);
    expect(params?.get('limit')).toBe('30');
    expect(params?.has('status')).toBe(false);
    expect(params?.has('kind')).toBe(false);

    const [shot, crashRow] = rows as [HTMLElement, HTMLElement];
    expect(within(shot).getByRole('link', { name: 'The timer skips a lap' })).toHaveAttribute(
      'href',
      `/settings/feedback/${SHOT}`,
    );
    expect(within(shot).getByTestId('feedback-thumbnail')).toHaveAttribute('src', shotUrl(SHOT, 0));
    expect(shot).toHaveTextContent('New');
    expect(within(shot).getByTestId('feedback-source')).toHaveTextContent('TestFlight');
    expect(shot).toHaveTextContent('0.4.5 (20261201.092155)');
    expect(shot).toHaveTextContent('iPhone17,1');

    expect(within(crashRow).getByRole('link', { name: 'No comment' })).toBeInTheDocument();
    expect(within(crashRow).queryByTestId('feedback-thumbnail')).toBeNull();
    expect(crashRow).toHaveTextContent('Triaged');
    expect(crashRow).toHaveTextContent('Crash');
  });

  it('sends the status and kind filters, and keeps them in the URL', async () => {
    const router = renderAt('/settings/feedback');
    await screen.findAllByRole('listitem');
    const user = userEvent.setup();

    await user.click(
      within(screen.getByRole('radiogroup', { name: 'Status' })).getByLabelText('Triaged'),
    );
    await waitFor(() => expect(lastList()?.getAll('status')).toEqual(['triaged']));
    expect(await screen.findAllByRole('listitem')).toHaveLength(1);

    await user.click(
      within(screen.getByRole('radiogroup', { name: 'Kind' })).getByLabelText('Screenshots'),
    );
    await waitFor(() => expect(lastList()?.get('kind')).toBe('screenshot'));
    expect(lastList()?.getAll('status')).toEqual(['triaged']);
    expect(await screen.findByText('No feedback matches')).toBeInTheDocument();
    expect(router.state.location.search).toBe('?status=triaged&kind=screenshot');

    await user.click(
      within(screen.getByRole('radiogroup', { name: 'Status' })).getByLabelText('All'),
    );
    await waitFor(() => expect(lastList()?.has('status')).toBe(false));
    expect(router.state.location.search).toBe('?kind=screenshot');
  });

  it('loads the next page with the cursor and the same filters', async () => {
    server.feedback = Array.from({ length: 31 }, (_, i) =>
      item(`7f1c0000-0000-4000-8000-${String(i).padStart(12, '0')}`, {
        submitted_at: new Date(Date.UTC(2026, 10, 1) + i * 60_000).toISOString(),
        summary: `Item ${String(i)}`,
      }),
    );
    renderAt('/settings/feedback?kind=screenshot');
    expect(await screen.findAllByRole('listitem')).toHaveLength(30);
    expect(lastList()?.has('cursor')).toBe(false);

    await userEvent.setup().click(screen.getByRole('button', { name: 'Load more' }));
    expect(await screen.findByText('Item 0')).toBeInTheDocument();
    const next = lastList();
    expect(next?.get('cursor')).toBe('c:7f1c0000-0000-4000-8000-000000000001');
    expect(next?.get('kind')).toBe('screenshot');
    expect(next?.getAll('include')).toEqual(['build', 'device', 'screenshots']);
    expect(screen.getAllByRole('listitem')).toHaveLength(31);
    expect(screen.queryByRole('button', { name: 'Load more' })).toBeNull();
  });
});

describe('feedback detail', () => {
  it('renders the comment, screenshots, triage and metadata with include=all', async () => {
    renderAt(`/settings/feedback/${SHOT}`);
    const comment = await screen.findByText(/The timer skips a lap/);
    expect(comment).toHaveClass('whitespace-pre-wrap');
    expect(comment.textContent).toBe('The timer skips a lap\n\nwhen I lock the phone.');
    expect(gets(`/api/v1/feedback/${SHOT}`).at(-1)?.getAll('include')).toEqual(['all']);

    const img = screen.getByRole('img', { name: 'Screenshot 1' });
    expect(img).toHaveAttribute('src', shotUrl(SHOT, 0));
    expect(img.closest('a')).toHaveAttribute('href', shotUrl(SHOT, 0));
    expect(img.closest('a')).toHaveAttribute('target', '_blank');
    expect(screen.getByText('Screenshot 2 unavailable')).toBeInTheDocument();
    expect(screen.getByText(/larger than the size limit/)).toBeInTheDocument();
    expect(screen.queryByText('Crash log')).toBeNull();

    expect(
      within(screen.getByRole('radiogroup', { name: 'Status' })).getByLabelText('New'),
    ).toBeChecked();
    expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled();

    const details = screen.getByText('Reporter').closest('dl');
    expect(details).toHaveTextContent('Sam Tester · tester@example.com');
    expect(details).toHaveTextContent('IOS 26.1');
    expect(details).toHaveTextContent('81%');
    expect(details).toHaveTextContent('402 × 874 pt');
    expect(details).toHaveTextContent('12 min');
    expect(details).not.toHaveTextContent('Ingest');
    expect(screen.getByTestId('feedback-source')).toHaveTextContent('TestFlight');
  });

  it('shows a crash log collapsed in a monospace block, marked truncated', async () => {
    server.feedback[1] = {
      ...crash,
      ingest: {
        source_id: 'asc-crash',
        received_at: '2026-11-30T09:00:05Z',
        ingest_state: 'partial',
        ingest_error: 'crash log 500',
        webhook_event_id: null,
      },
    };
    renderAt(`/settings/feedback/${CRASH}`);
    expect(await screen.findByText('No comment')).toBeInTheDocument();
    const summary = screen.getByText('Crash log');
    const details = summary.closest('details');
    expect(details?.open).toBe(false);
    const pre = details?.querySelector('pre');
    expect(pre).toHaveClass('font-mono', 'overflow-x-auto');
    expect(pre?.textContent).toBe('Thread 0 Crashed:\n0 trackR 0x1');
    expect(details).toHaveTextContent('Truncated');
    expect(screen.queryByRole('img')).toBeNull();
    expect(screen.getByText('Partial: crash log 500')).toBeInTheDocument();
  });

  it('saves only the changed fields, then refreshes', async () => {
    server.feedback.push(
      item(BARE, {
        triage: {
          note: 'Seen before',
          issue_url: 'https://github.com/o/r/issues/1',
          updated_at: '2026-12-01T10:00:00Z',
        },
      }),
    );
    renderAt(`/settings/feedback/${BARE}`);
    const user = userEvent.setup();
    const note = await screen.findByLabelText(/Note/);
    expect(note).toHaveValue('Seen before');

    await user.clear(note);
    await user.type(note, 'Repro on 26.1');
    const before = gets(`/api/v1/feedback/${BARE}`).length;
    await user.click(screen.getByRole('button', { name: 'Save' }));

    expect(await screen.findByText('Feedback saved')).toBeInTheDocument();
    const patches = server.requests.filter((r) => r.method === 'PATCH');
    expect(patches).toHaveLength(1);
    expect(new URL(patches[0]?.url ?? '').pathname).toBe(`/api/v1/feedback/${BARE}`);
    expect(patches[0]?.body).toEqual({ note: 'Repro on 26.1' });
    await waitFor(() => expect(gets(`/api/v1/feedback/${BARE}`).length).toBeGreaterThan(before));
    await waitFor(() => expect(screen.getByRole('button', { name: 'Save' })).toBeDisabled());

    // A status change and a cleared link: those two fields, the link as null.
    await user.click(
      within(screen.getByRole('radiogroup', { name: 'Status' })).getByLabelText('Done'),
    );
    await user.clear(screen.getByLabelText(/Issue URL/));
    await user.click(screen.getByRole('button', { name: 'Save' }));
    await waitFor(() =>
      expect(server.requests.filter((r) => r.method === 'PATCH')).toHaveLength(2),
    );
    expect(server.requests.filter((r) => r.method === 'PATCH')[1]?.body).toEqual({
      status: 'done',
      issue_url: null,
    });
    await waitFor(() =>
      expect(
        within(screen.getByRole('radiogroup', { name: 'Status' })).getByLabelText('Done'),
      ).toBeChecked(),
    );
    expect(server.feedback.find((f) => f.id === BARE)?.status).toBe('done');
  });
});

describe('feedback triage', () => {
  it('invalidates the list after a save, so it shows the new status', async () => {
    const router = renderAt('/settings/feedback', Infinity);
    const user = userEvent.setup();
    await user.click(await screen.findByRole('link', { name: 'The timer skips a lap' }));
    await user.click(
      within(await screen.findByRole('radiogroup', { name: 'Status' })).getByLabelText('Done'),
    );
    await user.click(screen.getByRole('button', { name: 'Save' }));
    expect(await screen.findByText('Feedback saved')).toBeInTheDocument();
    const lists = gets('/api/v1/feedback').length;

    await router.navigate(-1);
    await waitFor(() => expect(gets('/api/v1/feedback').length).toBeGreaterThan(lists));
    const [row] = await screen.findAllByRole('listitem');
    await waitFor(() => expect(row).toHaveTextContent('Done'));
  });

  it('keeps a draft when the item is refetched with someone else’s change', async () => {
    renderAt(`/settings/feedback/${SHOT}`);
    const user = userEvent.setup();
    const note = await screen.findByLabelText(/Note/);
    await user.type(note, 'My draft');

    const stored = server.feedback.find((f) => f.id === SHOT);
    if (!stored) throw new Error('no item');
    stored.status = 'triaged';
    await qc.refetchQueries();
    await waitFor(() => expect(screen.getAllByText('Triaged').length).toBeGreaterThan(1));
    expect(screen.getByLabelText(/Note/)).toHaveValue('My draft');
  });

  it('leaves a stored note’s whitespace alone when only the status changes', async () => {
    server.feedback.push(
      item(BARE, {
        triage: { note: '  indented\n', issue_url: null, updated_at: '2026-12-01T10:00:00Z' },
      }),
    );
    renderAt(`/settings/feedback/${BARE}`);
    const user = userEvent.setup();
    await user.click(
      within(await screen.findByRole('radiogroup', { name: 'Status' })).getByLabelText('Triaged'),
    );
    await user.click(screen.getByRole('button', { name: 'Save' }));
    await waitFor(() =>
      expect(server.requests.filter((r) => r.method === 'PATCH')).toHaveLength(1),
    );
    expect(server.requests.find((r) => r.method === 'PATCH')?.body).toEqual({ status: 'triaged' });
  });
});

describe('feedback source label', () => {
  it('names known sources and words out any other one, with nothing TestFlight-specific', () => {
    expect(sourceLabel('testflight')).toBe('TestFlight');
    expect(sourceLabel('play_store')).toBe('Play store');
    expect(sourceLabel('in-app')).toBe('In app');
    expect(sourceLabel('toString')).toBe('ToString');
  });
});

describe('feedback offline policy', () => {
  it('never persists the feedback queries', () => {
    const persists = (op: string) =>
      persistOptions.dehydrateOptions?.shouldDehydrateQuery?.({
        state: { status: 'success' },
        queryKey: [{ _id: op }],
      } as never);
    expect(persists('listTopics')).toBe(true);
    for (const op of ['listFeedback', 'getFeedback', 'getFeedbackScreenshot'])
      expect(persists(op)).toBe(false);
  });
});
