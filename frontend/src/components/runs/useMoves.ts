/**
 * Moving a boundary or pause edge (lap-move.md §3.5): the models the run panel and the entry
 * detail build their Move sheet on.
 *
 * - {@link useLiveMove}: a run in the local view. Windows come from the local view's fold v5
 *   (pass 3's `window`), which already folds this device's queued moves, so the table and
 *   clocks show a move at once.
 * - {@link useEntryMove}: a stopped run's entry. The timing alone can't give exact windows
 *   (no gap edges, no void events), so the entry's run is fetched with `getRun` when the
 *   detail opens online ({@link useEntryRun}) and kept in the query cache, persisted like the
 *   entry. Windows and the projection are a local fold v5 of those events plus the queued
 *   moves. Without them (offline, never fetched), Move is unavailable: "Connect to move times."
 */
import { useQueryClient, useQuery } from '@tanstack/react-query';
import { useEffect, useMemo, useRef } from 'react';

import type { EntryOut } from '../../client';
import { getRunOptions, getRunQueryKey } from '../../client/@tanstack/react-query.gen';
import { useOnline } from '../../lib/network';
import type { RunEventPayload } from '../../lib/outbox/kinds';
import type { OutboxItem } from '../../lib/outbox/types';
import { useOutbox } from '../../lib/outbox/useOutbox';
import {
  moveSource,
  moveStamp,
  moveWindows,
  type FetchedRun,
  type RunContext,
} from '../../lib/runs/actions';
import { moveTargetOf, timingFromWire, type MoveTarget } from '../../lib/runs/fold';
import {
  hasQueuedMove,
  isOpen,
  projectedEntryTiming,
  type LocalRun,
} from '../../lib/runs/localView';
import type { StoredTimingWire, Timing } from '../../lib/runs/types';
import { useRuns } from '../../lib/runs/useRuns';
import { useRunActions, type RunActions } from './useRunActions';

/** Why Move is unavailable on an entry whose run's events aren't here (lap-move.md §3.5). */
export const CONNECT_TO_MOVE = 'Connect to move times.';

/** What a Move sheet needs of a run: its movable instants, and the action. */
export interface MoveModel {
  /**
   * Every boundary and pause edge that can be moved now, with its window (exclusive `lo`
   * and `hi`, `hi` capped at now; inclusive `min`/`max`). A row's boundary is the target
   * whose id is its segment's `event_id` (a lap or next) or its pause's `start_id` /
   * `end_id`; segment 0's start, a stop, and a gap's edges are never listed.
   */
  targets: readonly MoveTarget[];
  /** The window of event `id` (a segment's `event_id`, a pause's `start_id`/`end_id`), or null. */
  targetOf: (id: string | null | undefined) => MoveTarget | null;
  /**
   * Queue the move (`useRunActions().move`): rejects with `MoveRefused` when `to` is outside
   * the target's window at the confirm (nothing queued); null when the run's events are gone.
   */
  move: (target: string, to: number) => Promise<OutboxItem<RunEventPayload> | null>;
}

const lookup = (targets: readonly MoveTarget[]) => (id: string | null | undefined) =>
  id == null ? null : moveTargetOf(targets, id);

/**
 * The Move model of `run` as the caller has it (the run panel's run, from the local view,
 * whose events already carry this device's queued items), with `move` its `actions.move`.
 * Null while the context isn't known or the run is "resuming" from its entry (no events).
 */
export function liveMoveModel(
  run: LocalRun,
  ctx: RunContext | null,
  move: RunActions['move'],
): MoveModel | null {
  if (ctx === null || run.resuming) return null;
  const source = { runId: run.id, events: run.events, aliases: run.aliases, open: isOpen(run) };
  const targets = moveWindows(source, moveStamp(source));
  return {
    targets,
    targetOf: lookup(targets),
    move: (target, to) => move(run.id, ctx, target, to),
  };
}

/**
 * A live run's Move model (a run in the local view, open or just stopped): null when the run
 * isn't foldable here or is "resuming" from its entry (no events yet).
 */
export function useLiveMove(run: LocalRun | null | undefined, ctx: RunContext): MoveModel | null {
  const { runs } = useRuns();
  const { items } = useOutbox();
  const actions = useRunActions();
  const runId = run?.id ?? null;
  return useMemo(() => {
    if (runId === null) return null;
    const source = moveSource(runs, items, runId, null);
    if (source === null) return null;
    const targets = moveWindows(source, moveStamp(source));
    return {
      targets,
      targetOf: lookup(targets),
      move: (target, to) => actions.move(runId, ctx, target, to),
    };
  }, [runs, items, runId, ctx, actions]);
}

/**
 * The entry's run with its events (`getRun`), fetched while online for a timed entry whose
 * times weren't edited (an edited run voids every move, `run_edited`), and kept in the query
 * cache, which is persisted like the entry. Refetched when the entry's revision changes (a
 * late merge here or elsewhere). Null while not fetched (offline, never opened online).
 */
export function useEntryRun(
  entry: Pick<EntryOut, 'id' | 'revision'> & { timing?: { edited: boolean } | null },
): FetchedRun | null {
  const online = useOnline();
  const qc = useQueryClient();
  const wanted = entry.timing != null && !entry.timing.edited;
  const options = getRunOptions({ path: { run_id: entry.id } });
  const query = useQuery({ ...options, enabled: wanted && online });
  const revision = useRef(entry.revision);
  useEffect(() => {
    if (revision.current === entry.revision) return;
    revision.current = entry.revision;
    void qc.invalidateQueries({ queryKey: getRunQueryKey({ path: { run_id: entry.id } }) });
  }, [qc, entry.id, entry.revision]);
  return wanted ? (query.data ?? null) : null;
}

/** An entry's Move model (lap-move.md §3.5, §4.3). */
export interface EntryMoveModel extends MoveModel {
  /** Move can be offered: the run's events are here and its times weren't edited. */
  available: boolean;
  /** Why not, to show beside the disabled control ({@link CONNECT_TO_MOVE}); null otherwise. */
  unavailable: string | null;
  /**
   * The entry's timing (epoch ms) with this device's queued moves and removes of its run
   * applied, and `pending` until the ack (then the server's entry replaces it).
   */
  projected: { timing: Timing; pending: boolean };
  /** A move of the run is queued: Edit times holds back (saving would void it `run_edited`). */
  holdsEditTimes: boolean;
}

/**
 * The Move model of a stopped run's entry. `ctx` is the run's context (its topic and its own
 * version); null when not known (Move is then unavailable, with no reason to show).
 */
export function useEntryMove(
  entry: Pick<EntryOut, 'id' | 'revision'> & { timing: StoredTimingWire },
  ctx: RunContext | null,
): EntryMoveModel {
  const fetched = useEntryRun(entry);
  const { runs } = useRuns();
  const { items } = useOutbox();
  const actions = useRunActions();
  return useMemo(() => {
    const timing = timingFromWire(entry.timing);
    const projected = projectedEntryTiming({ id: entry.id, timing }, items, fetched);
    const holdsEditTimes = hasQueuedMove(items, entry.id);
    const source = timing.edited ? null : moveSource(runs, items, entry.id, fetched);
    const targets = source === null ? [] : moveWindows(source, moveStamp(source));
    const available = ctx !== null && source !== null && !timing.edited;
    return {
      available,
      unavailable: available || timing.edited || ctx === null ? null : CONNECT_TO_MOVE,
      projected,
      holdsEditTimes,
      targets,
      targetOf: lookup(targets),
      move: (target, to) =>
        ctx === null ? Promise.resolve(null) : actions.move(entry.id, ctx, target, to, { fetched }),
    };
  }, [entry.id, entry.timing, items, fetched, runs, ctx, actions]);
}
