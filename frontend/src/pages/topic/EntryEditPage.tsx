import { useQuery, useQueryClient } from '@tanstack/react-query';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Navigate, useLocation, useNavigate, useParams, useSearchParams } from 'react-router';

import { errorMessage } from '../../api/errors';
import { useDeleteEntryWithUndo, useUpdateEntry } from '../../api/mutations';
import {
  getEntryOptions,
  getEntryQueryKey,
  listTopicVersionsOptions,
} from '../../client/@tanstack/react-query.gen';
import { Page, TopBar } from '../../components/AppShell';
import { EntryForm, type EntryFormValues } from '../../components/answers/EntryForm';
import { contextFor } from '../../components/runs/context';
import { TimingSection } from '../../components/runs/TimingSection';
import { Button } from '../../components/ui/Button';
import { ChannelBadge } from '../../components/ChannelBadge';
import { Banner, VersionTag } from '../../components/ui/Card';
import { Icon } from '../../components/ui/Icon';
import { PageSpinner } from '../../components/ui/Spinner';
import { useToast } from '../../components/ui/Toast';
import { answerValuesFromEntry, archivedValuesInEntry } from '../../lib/answerSchema';
import { formatDateTime, toLocalInputValue } from '../../lib/dates';
import { isRunEvent } from '../../lib/outbox/kinds';
import { useOutbox } from '../../lib/outbox/useOutbox';
import { useRuns } from '../../lib/runs/useRuns';
import { useTopic } from './TopicLayout';

export function EntryEditPage() {
  const topic = useTopic();
  const { entryId = '' } = useParams();
  const navigate = useNavigate();
  const { toast } = useToast();
  const base = `/t/${topic.slug}`;
  // `?times=1` (the list's "Edit times", the stop toast's "Adjust times"): each arrival is one
  // request to open this entry's timing editor, kept until the editor has opened (the run may
  // still be syncing), then cleared. Requests are numbered so a new one is never taken for one
  // already handled. The parameter is dropped so Back and a reload show the entry.
  const [params, setParams] = useSearchParams();
  const location = useLocation();
  const [seen, setSeen] = useState<string | null>(null);
  const [requests, setRequests] = useState(0);
  const [timesRequest, setTimesRequest] = useState<{ entryId: string; n: number } | null>(null);
  if (params.get('times') === '1' && seen !== location.key) {
    setSeen(location.key);
    setRequests(requests + 1);
    setTimesRequest({ entryId, n: requests + 1 });
  }
  const requestHandled = useCallback(
    (n: number) => setTimesRequest((r) => (r?.n === n ? null : r)),
    [],
  );
  useEffect(() => {
    if (params.has('times'))
      setParams(
        (p) => {
          p.delete('times');
          return p;
        },
        { replace: true },
      );
  }, [params, setParams]);

  const entry = useQuery(getEntryOptions({ path: { entry_id: entryId } }));
  const versions = useQuery(listTopicVersionsOptions({ path: { ref: topic.slug } }));
  const update = useUpdateEntry();
  const deleteWithUndo = useDeleteEntryWithUndo();
  const { hiddenEntries } = useRuns();
  // This run's events still queued here (a Stop not yet synced): the entry isn't on the server
  // yet, so the page waits for them (and for the outbox to load, which says) and loads it after.
  const { items, loaded: outboxLoaded } = useOutbox();
  const runSyncing = items.some(
    (i) => isRunEvent(i) && i.status === 'pending' && i.payload.run_id === entryId.toLowerCase(),
  );
  // When they clear, the entry is fetched afresh: a fetch in flight started before the sync and
  // may answer from before it (and `refetch` would join it), so it is cancelled first.
  const qc = useQueryClient();
  const wasSyncing = useRef(false);
  useEffect(() => {
    if (wasSyncing.current && !runSyncing) {
      const queryKey = getEntryQueryKey({ path: { entry_id: entryId } });
      void qc.cancelQueries({ queryKey }).then(() => qc.refetchQueries({ queryKey }));
    }
    wasSyncing.current = runSyncing;
  }, [runSyncing, qc, entryId]);

  const version = useMemo(
    () => versions.data?.find((v) => v.version === entry.data?.version),
    [versions.data, entry.data?.version],
  );

  const prepared = useMemo(() => {
    if (!entry.data || !version) return null;
    const s = entry.data;
    const defaults: EntryFormValues = {
      answers: answerValuesFromEntry(version.questions, s.answers),
      captured_at: toLocalInputValue(new Date(s.captured_at)),
      source: s.source,
      notes: s.notes,
    };
    // What the form shows. A timed entry's time is its run's, edited in the Timing section:
    // an Edit times save changes captured_at, and mustn't reset the form.
    const signature = JSON.stringify({
      ...defaults,
      captured_at: s.timing ? null : defaults.captured_at,
    });
    return {
      defaults,
      signature,
      allowArchived: archivedValuesInEntry(version.questions, s.answers),
    };
  }, [entry.data, version]);

  // When what the form shows changes on the server: a clean form takes the new values (a
  // remount); a dirty one keeps the user's edits and says the entry changed, with Reload.
  const [dirty, setDirty] = useState(false);
  const [form, setForm] = useState<{ signature: string | null; generation: number }>({
    signature: null,
    generation: 0,
  });
  const changedElsewhere =
    prepared !== null && form.signature !== null && prepared.signature !== form.signature;
  if (prepared && (form.signature === null || (changedElsewhere && !dirty))) {
    setForm({ signature: prepared.signature, generation: form.generation + 1 });
  }
  const reloadForm = () => {
    if (!prepared) return;
    setDirty(false);
    setForm({ signature: prepared.signature, generation: form.generation + 1 });
  };

  const back = `${base}/entries`;

  // OQ-14 (timers2.md §5.3): an entry whose run is open or finishing here (a reopen) is
  // represented by the run, not shown as an entry.
  if (hiddenEntries.has(entryId.toLowerCase())) return <Navigate to={`${base}/record`} replace />;

  if (entry.isPending || versions.isPending || (entry.isError && (runSyncing || !outboxLoaded))) {
    return (
      <>
        <TopBar back={back} title="Edit entry" />
        {runSyncing ? <PageSpinner label="Waiting for this run to sync" /> : <PageSpinner />}
      </>
    );
  }
  if (entry.isError || versions.isError || !prepared || !version) {
    return (
      <>
        <TopBar back={back} title="Edit entry" />
        <Page>
          <Banner title="Could not load this entry">
            {entry.error
              ? errorMessage(entry.error)
              : versions.error
                ? errorMessage(versions.error)
                : 'Its topic version could not be found.'}
          </Banner>
        </Page>
      </>
    );
  }

  const s = entry.data;
  const outdated = s.version !== topic.current_version;

  return (
    <>
      <TopBar back={back} title="Edit entry" />
      <Page className="mx-auto max-w-2xl">
        <div className="flex flex-wrap items-center gap-2 text-sm text-muted">
          <VersionTag version={s.version} />
          <ChannelBadge channel={s.channel} />
          <span>logged {formatDateTime(s.created_at)}</span>
        </div>
        {outdated ? (
          <Banner tone="info" title={`Logged against version ${s.version}`}>
            Validated with that version’s questions so historic answers stay consistent.
          </Banner>
        ) : null}

        {s.timing ? (
          <TimingSection
            entry={{ ...s, timing: s.timing }}
            steps={version.timer?.steps ?? []}
            laps={version.timer?.laps ?? []}
            ctx={contextFor(
              { id: topic.id, slug: topic.slug, name: topic.name },
              versions.data,
              s.version,
            )}
            openRequest={timesRequest?.entryId === entryId ? timesRequest.n : 0}
            onOpenRequestHandled={requestHandled}
          />
        ) : null}

        {changedElsewhere && dirty ? (
          <Banner
            tone="warn"
            title="This entry changed elsewhere"
            action={
              <Button size="sm" onClick={reloadForm}>
                Reload
              </Button>
            }
          >
            Your edits below are kept. Reload shows the latest answers and notes and discards them.
          </Banner>
        ) : null}
        <EntryForm
          key={`${s.id}-${String(form.generation)}`}
          questions={version.questions}
          defaultValues={prepared.defaults}
          allowArchived={prepared.allowArchived}
          submitLabel="Save changes"
          // A timed entry edits only its notes: its time is the run's and its source the
          // start's (timers.md §11.1); captured_at is hidden and never sent.
          meta={s.timing ? 'notes' : 'all'}
          onDirtyChange={setDirty}
          secondaryAction={({ allowNavigation }) => (
            <Button
              variant="quiet-danger"
              size="lg"
              onClick={() => {
                // No blocking confirm: the entry vanishes now and an Undo toast holds the
                // actual DELETE back until it expires. Deleting discards any edits too.
                allowNavigation();
                void navigate(back);
                deleteWithUndo(s, topic);
              }}
              icon={<Icon name="trash" />}
              aria-label="Delete entry"
              className="px-4"
            >
              <span className="hidden sm:inline">Delete</span>
            </Button>
          )}
          onSubmit={async (v, { allowNavigation }) => {
            await update.mutateAsync({
              path: { entry_id: s.id },
              body: {
                // every key of the version: null clears a previously-set answer
                answers: v.answers,
                // A timed entry's captured_at is its run's end: the server refuses a change.
                ...(s.timing ? {} : { captured_at: v.captured_at }),
                source: v.source,
                notes: v.notes,
              },
            });
            toast({ title: 'Entry updated' });
            allowNavigation();
            void navigate(back);
          }}
        />
      </Page>
    </>
  );
}
