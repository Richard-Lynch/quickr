/** The Move models (lap-move.md §3.5): an entry's run fetched online, and Move without it. */
import 'fake-indexeddb/auto';

import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { act, renderHook, waitFor } from '@testing-library/react';
import type { ReactNode } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';

import type { RunOut } from '../../client';
import { getRunQueryKey } from '../../client/@tanstack/react-query.gen';
import { client } from '../../client/client.gen';
import { outbox, refreshOutboxSnapshot } from '../../lib/outbox/client';
import { memoryAckedStore, setAckedStore } from '../../lib/runs/acked';
import { timingToWire } from '../../lib/runs/fold';
import { LAP_CTX, T0, entryOf, ev, serverRun } from '../../test/runs';
import { ToastProvider } from '../ui/Toast';
import { CONNECT_TO_MOVE, useEntryMove } from './useMoves';

const S = 1000;
// The generated client validates ids as UUIDs.
const R1 = '0a000000-0000-4000-8000-000000000001';
const L1 = '0e000000-0000-4000-8000-000000000001';
const L2 = '0e000000-0000-4000-8000-000000000002';
const EVENTS = [
  ev(R1, 'start', T0),
  ev(L1, 'lap', T0 + 60 * S, { seg: 0 }),
  ev(L2, 'lap', T0 + 120 * S, { seg: 1 }),
  ev('0e000000-0000-4000-8000-000000000003', 'stop', T0 + 200 * S),
];
const TIMER = { steps: [] };
const RUN: RunOut = serverRun(R1, EVENTS, {
  timer: TIMER,
  topic_id: '6f1c0000-0000-4000-8000-0000000000a1',
});
const stored = entryOf(R1, EVENTS, TIMER);
const ENTRY = { id: R1, revision: 1, timing: timingToWire(stored.timing) };

afterEach(async () => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  client.setConfig({ baseUrl: '' });
  await outbox.clear();
  await refreshOutboxSnapshot();
});

function setup(opts: { online: boolean; cached?: RunOut }) {
  setAckedStore(memoryAckedStore());
  client.setConfig({ baseUrl: 'http://quickr.test' });
  vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(opts.online);
  const fetch = vi.fn((input: RequestInfo | URL) => {
    const url = input instanceof Request ? input.url : String(input);
    if (opts.online && url.endsWith(`/api/v1/runs/${R1}`))
      return Promise.resolve(
        new Response(JSON.stringify(RUN), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }),
      );
    if (url.endsWith('/api/v1/runs'))
      return Promise.resolve(
        new Response('[]', { status: 200, headers: { 'Content-Type': 'application/json' } }),
      );
    return Promise.reject(new TypeError('offline'));
  });
  vi.stubGlobal('fetch', fetch);
  const qc = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  if (opts.cached) qc.setQueryData(getRunQueryKey({ path: { run_id: R1 } }), opts.cached);
  const wrapper = ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={qc}>
      <ToastProvider>{children}</ToastProvider>
    </QueryClientProvider>
  );
  return { fetch, qc, ...renderHook(() => useEntryMove(ENTRY, LAP_CTX), { wrapper }) };
}

describe('useEntryMove', () => {
  it('fetches the run with its events when the entry opens online, then offers Move', async () => {
    const { result, fetch } = setup({ online: true });
    await waitFor(() => {
      expect(result.current.available).toBe(true);
    });
    expect(
      fetch.mock.calls.some(([u]) =>
        String(u instanceof Request ? u.url : u).endsWith(`/runs/${R1}`),
      ),
    ).toBe(true);
    expect(result.current.unavailable).toBeNull();
    expect(result.current.targetOf(L1)).toMatchObject({ lo: T0, hi: T0 + 120 * S });
    expect(result.current.holdsEditTimes).toBe(false);
  });

  it('offline and never fetched: Move is unavailable, "Connect to move times."', () => {
    const { result } = setup({ online: false });
    expect(result.current.available).toBe(false);
    expect(result.current.unavailable).toBe(CONNECT_TO_MOVE);
    expect(result.current.targets).toEqual([]);
  });

  it('offline with the run kept from before: Move works, projects the queued move, holds Edit times', async () => {
    const { result } = setup({ online: false, cached: RUN });
    expect(result.current.available).toBe(true);
    await act(async () => {
      await result.current.move(L2, T0 + 100 * S);
    });
    await refreshOutboxSnapshot();
    await waitFor(() => {
      expect(result.current.projected.pending).toBe(true);
    });
    expect(result.current.holdsEditTimes).toBe(true);
    expect(result.current.projected.timing.segments.map((x) => x.ended_at)).toEqual([
      T0 + 60 * S,
      T0 + 100 * S,
      T0 + 200 * S,
    ]);
    const [item] = await outbox.list();
    expect(item?.payload).toMatchObject({ run_id: R1, event: { type: 'move', target: L2 } });
  });

  it('an edited entry offers no Move (every move would be void run_edited)', () => {
    setAckedStore(memoryAckedStore());
    const qc = new QueryClient();
    qc.setQueryData(getRunQueryKey({ path: { run_id: R1 } }), RUN);
    const wrapper = ({ children }: { children: ReactNode }) => (
      <QueryClientProvider client={qc}>
        <ToastProvider>{children}</ToastProvider>
      </QueryClientProvider>
    );
    const edited = { ...ENTRY, timing: { ...ENTRY.timing, edited: true } };
    const { result } = renderHook(() => useEntryMove(edited, LAP_CTX), { wrapper });
    expect(result.current.available).toBe(false);
    expect(result.current.unavailable).toBeNull();
  });
});
