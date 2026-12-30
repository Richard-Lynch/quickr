import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useState, type ReactNode } from 'react';
import { useParams } from 'react-router';

import { errorMessage, mapApiError } from '../../api/errors';
import { invalidateOperations } from '../../api/queryClient';
import { getFeedbackOptions, updateFeedbackMutation } from '../../client/@tanstack/react-query.gen';
import type { FeedbackOut, FeedbackUpdate } from '../../client';
import { Page, TopBar } from '../../components/AppShell';
import { Button } from '../../components/ui/Button';
import { Badge, Banner, Card, SectionTitle } from '../../components/ui/Card';
import { Field, Input, Textarea } from '../../components/ui/Field';
import { Icon } from '../../components/ui/Icon';
import { Segmented } from '../../components/ui/Segmented';
import { Skeleton } from '../../components/ui/Spinner';
import { useToast } from '../../components/ui/Toast';
import { formatDateTime } from '../../lib/dates';
import {
  buildLabel,
  SCREENSHOT_ERRORS,
  STATUS_LABELS,
  STATUSES,
  SourceChip,
  StatusBadge,
  type FeedbackStatus,
} from './feedbackUi';

const STATUS_OPTIONS = STATUSES.map((s) => ({ value: s, label: STATUS_LABELS[s] }));

const INGEST_LABELS = { complete: 'Complete', partial: 'Partial', failed: 'Failed' } as const;

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Card className="flex flex-col gap-3 p-4 sm:p-5">
      <SectionTitle>{title}</SectionTitle>
      {children}
    </Card>
  );
}

function formatBytes(n: number): string {
  const gb = n / 1e9;
  return gb >= 1 ? `${gb.toFixed(1)} GB` : `${Math.round(n / 1e6)} MB`;
}

function formatUptime(ms: number): string {
  const mins = Math.floor(ms / 60_000);
  if (mins < 1) return `${Math.round(ms / 1000)} s`;
  const h = Math.floor(mins / 60);
  return h > 0 ? `${h} h ${mins % 60} min` : `${mins} min`;
}

/** The metadata `dl`'s rows: label and text, rows without a value left out. */
function metadata(item: FeedbackOut): [string, string][] {
  const d = item.device;
  const r = item.reporter;
  const name = [r?.first_name, r?.last_name].filter(Boolean).join(' ');
  const reporter = [name, r?.email].filter(Boolean).join(' · ');
  const os = [d?.platform, d?.os_version].filter(Boolean).join(' ');
  const disk =
    d?.disk_bytes_available != null && d.disk_bytes_total != null
      ? `${formatBytes(d.disk_bytes_available)} free of ${formatBytes(d.disk_bytes_total)}`
      : null;
  const screen =
    d?.screen_width_pt != null && d.screen_height_pt != null
      ? `${d.screen_width_pt} × ${d.screen_height_pt} pt`
      : null;
  const s = item.ingest;
  const rows: [string, string | null | undefined][] = [
    ['Reporter', reporter],
    ['Build', buildLabel(item.build)],
    ['Device', d?.model],
    ['OS', os],
    ['Locale', [d?.locale, d?.time_zone].filter(Boolean).join(' · ')],
    ['Connection', d?.connection_type],
    ['Battery', d?.battery_percent != null ? `${d.battery_percent}%` : null],
    ['Uptime', d?.app_uptime_ms != null ? formatUptime(d.app_uptime_ms) : null],
    ['Disk', disk],
    ['Screen', screen],
    ['Submitted', formatDateTime(item.submitted_at)],
    ['Received', s ? formatDateTime(s.received_at) : null],
    [
      'Ingest',
      s && s.ingest_state !== 'complete'
        ? `${INGEST_LABELS[s.ingest_state]}${s.ingest_error ? `: ${s.ingest_error}` : ''}`
        : null,
    ],
  ];
  return rows.filter((r): r is [string, string] => Boolean(r[1]));
}

function Screenshots({ item }: { item: FeedbackOut }) {
  const shots = item.screenshots ?? [];
  if (shots.length === 0) return null;
  return (
    <Section title={shots.length === 1 ? 'Screenshot' : 'Screenshots'}>
      {shots.map((s) =>
        s.available && s.url ? (
          <a
            key={s.index}
            href={s.url}
            target="_blank"
            rel="noreferrer"
            className="block overflow-hidden rounded-xl border border-line bg-sunken"
          >
            <img
              src={s.url}
              alt={`Screenshot ${s.index + 1}`}
              width={s.width ?? undefined}
              height={s.height ?? undefined}
              className="h-auto w-full"
            />
          </a>
        ) : (
          <Banner key={s.index} tone="warn" title={`Screenshot ${s.index + 1} unavailable`}>
            {s.error ? SCREENSHOT_ERRORS[s.error] : 'The image isn’t available.'}
          </Banner>
        ),
      )}
    </Section>
  );
}

function CrashLog({ log }: { log: FeedbackOut['crash_log'] }) {
  return (
    <details className="group rounded-card border border-line bg-surface shadow-card">
      <summary className="flex min-h-13 cursor-pointer list-none items-center gap-3 px-4 font-display text-lg font-semibold tracking-tight select-none">
        <Icon name="alert" className="size-5 text-danger" />
        <span className="min-w-0 flex-1">Crash log</span>
        {log?.truncated ? <Badge tone="warn">Truncated</Badge> : null}
        <Icon name="chevronDown" className="size-4 transition-transform group-open:rotate-180" />
      </summary>
      <div className="px-4 pb-4">
        {log?.text ? (
          <>
            <pre className="max-h-[70vh] overflow-x-auto rounded-xl bg-sunken p-3 font-mono text-xs leading-relaxed text-ink">
              {log.text}
            </pre>
            {log.truncated ? (
              <p className="mt-2 text-xs text-muted">
                The log was truncated: only its start is stored.
              </p>
            ) : null}
          </>
        ) : (
          <p className="text-sm text-muted">App Store Connect no longer had this crash log.</p>
        )}
      </div>
    </details>
  );
}

/** What the triage form changed, as a PATCH body; an emptied field clears. */
function changes(
  item: FeedbackOut,
  form: { status: FeedbackStatus; note: string; issueUrl: string },
): FeedbackUpdate {
  const body: FeedbackUpdate = {};
  // The note is compared as typed: the stored one keeps its whitespace (§9.3).
  const note = form.note;
  const url = form.issueUrl.trim();
  if (form.status !== item.status) body.status = form.status;
  if (note !== (item.triage?.note ?? '')) body.note = note || null;
  if (url !== (item.triage?.issue_url ?? '')) body.issue_url = url || null;
  return body;
}

/** Status, note and issue link; the issue link is only ever set here, by hand. */
function Triage({ item }: { item: FeedbackOut }) {
  const qc = useQueryClient();
  const { toast } = useToast();
  const [status, setStatus] = useState(item.status);
  const [note, setNote] = useState(item.triage?.note ?? '');
  const [issueUrl, setIssueUrl] = useState(item.triage?.issue_url ?? '');
  const [urlError, setUrlError] = useState<string | undefined>();
  const update = useMutation(updateFeedbackMutation());
  const body = changes(item, { status, note, issueUrl });
  const dirty = Object.keys(body).length > 0;

  const save = () => {
    setUrlError(undefined);
    update.mutate(
      { path: { feedback_id: item.id }, body },
      {
        onSuccess: (saved) => {
          // The saved values become the form's; a refetch alone never resets a draft.
          setStatus(saved.status);
          setNote(saved.triage?.note ?? '');
          setIssueUrl(saved.triage?.issue_url ?? '');
          toast({ title: 'Feedback saved', tone: 'ok' });
          void invalidateOperations(qc, ['listFeedback', 'getFeedback']);
        },
        onError: (error) => {
          const mapped = mapApiError(error);
          const onUrl = mapped.fieldErrors.find((f) => f.path === 'issue_url');
          if (onUrl) setUrlError(onUrl.message);
          else toast({ title: 'Could not save', description: mapped.message, tone: 'danger' });
        },
      },
    );
  };

  return (
    <Section title="Triage">
      <Segmented
        label="Status"
        size="md"
        value={status}
        options={STATUS_OPTIONS}
        onChange={setStatus}
      />
      <Field label="Note" optional>
        {({ id }) => (
          <Textarea
            id={id}
            value={note}
            maxLength={4000}
            onChange={(e) => setNote(e.target.value)}
          />
        )}
      </Field>
      <Field label="Issue URL" optional error={urlError}>
        {({ id, describedBy, invalid }) => (
          <Input
            id={id}
            type="url"
            inputMode="url"
            placeholder="https://github.com/…"
            value={issueUrl}
            maxLength={2048}
            aria-describedby={describedBy}
            aria-invalid={invalid || undefined}
            onChange={(e) => setIssueUrl(e.target.value)}
          />
        )}
      </Field>
      <div>
        <Button variant="primary" disabled={!dirty} loading={update.isPending} onClick={save}>
          Save
        </Button>
      </div>
    </Section>
  );
}

/** One feedback item in full (feedback.md §11). */
export function FeedbackDetailPage() {
  const { id = '' } = useParams();
  const feedback = useQuery(
    getFeedbackOptions({ path: { feedback_id: id }, query: { include: ['all'] } }),
  );
  const item = feedback.data;

  return (
    <>
      <TopBar back="/settings/feedback" title="Feedback" />
      <Page className="mx-auto max-w-2xl gap-4">
        {feedback.isError ? (
          <Banner title="Could not load this feedback">{errorMessage(feedback.error)}</Banner>
        ) : !item ? (
          <div className="flex flex-col gap-3">
            <Skeleton className="h-24 rounded-card" />
            <Skeleton className="h-96 rounded-card" />
          </div>
        ) : (
          <>
            <div className="flex flex-wrap items-center gap-2 text-sm text-muted">
              <StatusBadge status={item.status} />
              <SourceChip source={item.source} />
              <Badge tone={item.kind === 'crash' ? 'danger' : 'neutral'}>
                {item.kind === 'crash' ? 'Crash' : 'Screenshot'}
              </Badge>
              <time dateTime={item.submitted_at}>{formatDateTime(item.submitted_at)}</time>
            </div>

            <Section title="Comment">
              {item.comment?.text ? (
                <p className="whitespace-pre-wrap">{item.comment.text}</p>
              ) : (
                <p className="text-muted">No comment</p>
              )}
            </Section>

            <Screenshots item={item} />
            {item.kind === 'crash' ? <CrashLog log={item.crash_log} /> : null}

            <Triage key={item.id} item={item} />

            <Section title="Details">
              <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1.5 text-sm">
                {metadata(item).map(([label, value]) => (
                  <div key={label} className="contents">
                    <dt className="text-muted">{label}</dt>
                    <dd className="min-w-0 break-words">{value}</dd>
                  </div>
                ))}
              </dl>
            </Section>
          </>
        )}
      </Page>
    </>
  );
}
