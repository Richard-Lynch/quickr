import { useInfiniteQuery } from '@tanstack/react-query';
import { Link, useSearchParams } from 'react-router';

import { errorMessage } from '../../api/errors';
import { listFeedbackInfiniteOptions } from '../../client/@tanstack/react-query.gen';
import type { FeedbackOut } from '../../client';
import { Page, TopBar } from '../../components/AppShell';
import { Button } from '../../components/ui/Button';
import { Banner, Card, EmptyState } from '../../components/ui/Card';
import { Icon } from '../../components/ui/Icon';
import { Segmented } from '../../components/ui/Segmented';
import { Skeleton } from '../../components/ui/Spinner';
import { formatDateTime, formatRelative } from '../../lib/dates';
import {
  buildLabel,
  isKind,
  isStatus,
  STATUS_LABELS,
  STATUSES,
  SourceChip,
  StatusBadge,
  type FeedbackKind,
  type FeedbackStatus,
} from './feedbackUi';

const PAGE = 30;

const STATUS_OPTIONS: readonly { value: FeedbackStatus | 'all'; label: string }[] = [
  { value: 'all', label: 'All' },
  ...STATUSES.map((s) => ({ value: s, label: STATUS_LABELS[s] })),
];

const KIND_OPTIONS: readonly { value: FeedbackKind | 'all'; label: string }[] = [
  { value: 'all', label: 'All' },
  { value: 'screenshot', label: 'Screenshots' },
  { value: 'crash', label: 'Crashes' },
];

/** The filters live in the URL, like the entry filters, so they survive reloads and back. */
function useFeedbackFilters() {
  const [params, setParams] = useSearchParams();
  const rawStatus = params.get('status');
  const rawKind = params.get('kind');
  const status = isStatus(rawStatus) ? rawStatus : null;
  const kind = isKind(rawKind) ? rawKind : null;
  const set = (key: 'status' | 'kind', value: string) =>
    setParams(
      (p) => {
        const next = new URLSearchParams(p);
        if (value === 'all') next.delete(key);
        else next.set(key, value);
        return next;
      },
      { replace: true },
    );
  return { status, kind, set };
}

/** The row's picture: the first available screenshot, else a glyph for its kind. */
function Thumbnail({ item }: { item: FeedbackOut }) {
  const shot = item.screenshots?.find((s) => s.available && s.url);
  if (shot?.url) {
    return (
      <img
        src={shot.url}
        alt=""
        loading="lazy"
        data-testid="feedback-thumbnail"
        className="size-14 shrink-0 rounded bg-sunken object-cover"
      />
    );
  }
  return (
    <span className="grid size-14 shrink-0 place-items-center rounded bg-sunken text-muted">
      <Icon name={item.kind === 'crash' ? 'alert' : 'eye'} className="size-6" />
    </span>
  );
}

function FeedbackRow({ item }: { item: FeedbackOut }) {
  const build = buildLabel(item.build);
  const model = item.device?.model ?? null;
  return (
    <li>
      <Card className="relative flex items-center gap-3 p-3 active:scale-[0.99]">
        <Thumbnail item={item} />
        <div className="min-w-0 flex-1">
          <div className="flex items-center gap-2">
            <Link
              to={`/settings/feedback/${item.id}`}
              className={
                item.summary
                  ? 'min-w-0 flex-1 truncate font-semibold after:absolute after:inset-0'
                  : 'min-w-0 flex-1 truncate font-semibold text-muted after:absolute after:inset-0'
              }
            >
              {item.summary || 'No comment'}
            </Link>
            <StatusBadge status={item.status} />
          </div>
          <div className="mt-1 flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted">
            <SourceChip source={item.source} />
            {item.kind === 'crash' ? (
              <span className="font-semibold text-danger">Crash</span>
            ) : null}
            {build ? <span className="font-mono">{build}</span> : null}
            {model ? <span>{model}</span> : null}
            <time dateTime={item.submitted_at} title={formatDateTime(item.submitted_at)}>
              {formatRelative(item.submitted_at)}
            </time>
          </div>
        </div>
        <Icon name="chevronRight" className="size-4 shrink-0 text-muted" />
      </Card>
    </li>
  );
}

/** Settings ▸ Feedback: feedback from every source, newest first (feedback.md §11). */
export function FeedbackListPage() {
  const { status, kind, set } = useFeedbackFilters();
  const feedback = useInfiniteQuery({
    ...listFeedbackInfiniteOptions({
      query: {
        include: ['build', 'device', 'screenshots'],
        limit: PAGE,
        ...(status ? { status: [status] } : {}),
        ...(kind ? { kind } : {}),
      },
    }),
    // The object form: the generated helper merges it into the request as it is.
    initialPageParam: { query: {} },
    getNextPageParam: (last) =>
      last.next_cursor ? { query: { cursor: last.next_cursor } } : undefined,
  });
  const items = feedback.data?.pages.flatMap((p) => p.items) ?? [];
  const filtered = status !== null || kind !== null;

  return (
    <>
      <TopBar back="/settings" title="Feedback" />
      <Page className="mx-auto max-w-2xl gap-4">
        <div className="flex flex-col gap-2 sm:flex-row sm:flex-wrap">
          <Segmented
            label="Status"
            value={status ?? 'all'}
            options={STATUS_OPTIONS}
            onChange={(v) => set('status', v)}
          />
          <Segmented
            label="Kind"
            value={kind ?? 'all'}
            options={KIND_OPTIONS}
            onChange={(v) => set('kind', v)}
          />
        </div>

        {feedback.isError ? (
          <Banner title="Could not load feedback">{errorMessage(feedback.error)}</Banner>
        ) : feedback.isPending ? (
          <div className="flex flex-col gap-3">
            {Array.from({ length: 4 }, (_, i) => (
              <Skeleton key={i} className="h-20 rounded-card" />
            ))}
          </div>
        ) : items.length === 0 ? (
          <EmptyState title={filtered ? 'No feedback matches' : 'No feedback yet'}>
            {filtered
              ? 'Try another status or kind.'
              : 'Screenshots, comments and crash reports from testers show up here.'}
          </EmptyState>
        ) : (
          <>
            <ul className="flex flex-col gap-3">
              {items.map((item) => (
                <FeedbackRow key={item.id} item={item} />
              ))}
            </ul>
            {feedback.hasNextPage ? (
              <div className="flex justify-center">
                <Button
                  onClick={() => void feedback.fetchNextPage()}
                  loading={feedback.isFetchingNextPage}
                >
                  Load more
                </Button>
              </div>
            ) : null}
          </>
        )}
      </Page>
    </>
  );
}
