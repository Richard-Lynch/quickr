"""Runs: ``recordRunEvent``, ``getRun`` and ``listRuns`` (docs/specs/timers.md §3, §4.4, §4.5, §6).

A run is a server entity while it is open (``running``, ``paused``) or ``finishing``; it
becomes an entry with the same id when it is finished. Every tap is one event, stored as it
arrives and folded with :func:`app.services.run_fold.fold`, the pure reference that the PWA
and iOS ports match.

Every event runs inside the feed writer, so two devices' taps on one run never interleave:
resolve an alias, insert the event (or replay it), decide its effect, fold, update the run,
create or update the entry, write the change log. Most effects come from the fold. The
server decides the rest itself and records them in the event's ``payload["effect"]``, so a
later refold keeps them:

- ``finish`` (§3.6), and a second ``stop`` that carries answers, which is applied as one;
- the discard of a ``finishing`` run (§3.7);
- every event on a run that can no longer change: discarded (``already_closed``), its
  entry deleted (``entry_deleted``) or its times edited (``run_edited``). Such a run is
  never folded again, which is the fold's ``frozen`` cut-off at the first such event.

Change log (§2.4, timers2.md §4.4): a run upsert while it is open or finishing; on close the
stop's entry upsert (if any) first, then the run's delete. Only a discard that leaves the run
``discarded`` tombstones it: a stopped run keeps its id (its row reserves it) and can be
reopened. A late merge into a stopped run changes the entry, never the run item.

Reopen and remove (timers2.md §4): a ``reopen`` naming the terminal stop opens a stopped or
finishing run again (its entry stays, as of the last stop); the next stop is a re-stop that
replaces the entry's timing, and a discard reverts the reopen. A ``remove`` deletes a pause, a
lap boundary or a reopened stop's gap pause: on a stopped run it is a late merge like a late tap.

Push work (Live Activities, T-LAPUSH) never runs in the writer: the route schedules
:func:`after_run_event` as a background task once the response is sent.
"""

from __future__ import annotations

import logging
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any, Literal
from uuid import UUID, uuid4

from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import read_snapshot
from app.errors import (
    BeforeStart,
    Conflict,
    EventConflict,
    IdConflict,
    InvalidRequest,
    NotFound,
    RunDeleted,
    RunOpen,
    RunTooLong,
    RunTooManyEvents,
    TopicArchived,
    TopicNotTimed,
)
from app.models import (
    Channel,
    Entry,
    FeedKind,
    FeedOp,
    Run,
    RunAlias,
    RunEvent,
    RunEventType,
    RunStatus,
    Topic,
    TopicStatus,
    TopicVersion,
)
from app.schemas.api import (
    EntryUpdate,
    FieldIssue,
    RunDevice,
    RunEventIn,
    RunEventOut,
    RunEventResult,
    RunEventResultEvent,
    RunListStatus,
    RunOut,
    RunState,
)
from app.schemas.limits import MAX_RUN_EVENTS, RUN_START_MAX_AGE_DAYS
from app.services import entries as entry_svc
from app.services import run_backdate, run_fold
from app.services.answers import validate_answers
from app.services.feed import is_deleted, log_change, tombstone, writer
from app.services.push import live_activity
from app.services.topics import parse_questions, resolve_topic

log = logging.getLogger(__name__)

OPEN = (RunStatus.running, RunStatus.paused)
type Effect = tuple[Literal["applied", "void"], str | None]
APPLIED: Effect = ("applied", None)


def now() -> datetime:
    """The server clock for the start-age bound (tests replace it)."""
    return datetime.now(UTC)


def _ms(at: datetime) -> datetime:
    """``at`` truncated to whole milliseconds (§2.3)."""
    return run_fold.from_ms(run_fold.to_ms(at))


def _ms_or_none(at: datetime | None) -> int | None:
    return None if at is None else run_fold.to_ms(at)


@dataclass(frozen=True, slots=True)
class Recorded:
    result: RunEventResult
    created: bool  # the call created the run (or merged its start): 201
    replayed: bool = False  # the same event again: nothing changed
    reopened: bool = False  # an applied reopen: the run is open again (timers2.md §4.6)
    quiet: bool = False  # a mark: no Live Activity update (run-epic.md §1.3)


# --- reads ------------------------------------------------------------------------------


async def _resolve(db: AsyncSession, run_id: UUID) -> Run | None:
    """The run with this id, or the run this alias was merged into."""
    run = await db.get(Run, run_id, populate_existing=True)
    if run is not None:
        return run
    target = await db.scalar(select(RunAlias.run_id).where(RunAlias.id == run_id))
    return None if target is None else await db.get(Run, target, populate_existing=True)


async def _events(db: AsyncSession, run_id: UUID) -> list[RunEvent]:
    stmt = select(RunEvent).where(RunEvent.run_id == run_id).order_by(RunEvent.arrival)
    return list((await db.execute(stmt.execution_options(populate_existing=True))).scalars())


async def run_out(db: AsyncSession, run: Run) -> RunOut:
    effects: Mapping[str, Mapping[str, Any]] = run.state["effects"]
    aliases = (await db.execute(select(RunAlias.id).where(RunAlias.run_id == run.id))).scalars()
    return RunOut(
        id=run.id,
        topic_id=run.topic_id,
        version=run.version,
        status=run.status.value,
        revision=run.revision,
        started_at=run.started_at,
        ended_at=run.ended_at,
        edited=run.edited,
        events=[
            RunEventOut(
                id=e.id,
                type=e.type.value,
                at=e.at,
                seg=e.seg,
                step=e.step,
                pause_id=e.pause_id,
                target=e.target_id,
                to=e.to_at,
                lap_type=e.lap_type,
                label=e.label,
                kind=e.kind,
                excluded=e.excluded,
                gap=_gap(e),
                auto=e.auto,
                arrival=e.arrival,
                effect=effects[str(e.id)]["effect"],
                reason=effects[str(e.id)]["reason"],
                source=e.source,
            )
            for e in await _events(db, run.id)
        ],
        state=RunState.model_validate(run.state),
        aliases=sorted(aliases, key=str),
    )


async def get_run(db: AsyncSession, run_id: UUID) -> RunOut:
    await read_snapshot(db)
    try:
        run = await _resolve(db, run_id)
        if run is None:
            raise NotFound(f"run '{run_id}' not found")
        return await run_out(db, run)
    finally:
        await db.rollback()  # ends the snapshot


async def list_runs(
    db: AsyncSession, statuses: Sequence[RunListStatus], topic_ref: str | None = None
) -> list[RunOut]:
    """Open (``running``, ``paused``) and/or ``finishing`` runs, oldest start first."""
    wanted = [s for name in set(statuses) for s in (OPEN if name == "open" else (RunStatus.finishing,))]
    stmt = select(Run).where(Run.status.in_(wanted))
    await read_snapshot(db)
    try:
        if topic_ref is not None:
            stmt = stmt.where(Run.topic_id == (await resolve_topic(db, topic_ref)).id)
        runs = (await db.execute(stmt.order_by(Run.started_at, Run.id))).scalars().all()
        return [await run_out(db, r) for r in runs]
    finally:
        await db.rollback()  # ends the snapshot


async def _result(db: AsyncSession, run: Run, event_id: UUID) -> RunEventResult:
    out = await run_out(db, run)
    effect = out.state.effects[str(event_id)]
    entry = None
    if run.status == RunStatus.stopped and run.entry_id is not None:
        entry = await entry_svc.get_entry(db, run.entry_id)
    return RunEventResult(
        event=RunEventResultEvent(id=event_id, effect=effect.effect, reason=effect.reason),
        run=out,
        entry=entry,
    )


# --- recordRunEvent ---------------------------------------------------------------------


@writer
async def record_event(db: AsyncSession, run_id: UUID, body: RunEventIn, channel: Channel) -> Recorded:
    at = _ms(body.at)
    run = await _resolve(db, run_id)
    if body.type == "start":
        if body.id != run_id:
            raise InvalidRequest(
                "a start's id is the run id",
                [FieldIssue(loc=["id"], message="must equal the run id in the path")],
            )
        if run is not None:
            return Recorded(await _replay(db, run, body, at), created=False, replayed=True)
        return await _start(db, run_id, body, at, channel)
    if run is None:
        if await is_deleted(db, FeedKind.run, run_id):
            raise RunDeleted(f"run '{run_id}' was deleted with its topic")
        raise NotFound(f"run '{run_id}' not found")
    if await db.get(RunEvent, body.id) is not None:
        return Recorded(await _replay(db, run, body, at), created=False, replayed=True)
    return await _record(db, run, body, at, channel)


async def _record(
    db: AsyncSession, run: Run, body: RunEventIn, at: datetime, channel: Channel, *, auto: bool = False
) -> Recorded:
    """Store one new event of ``run`` and apply it. ``auto`` marks a stop the server made
    (run-epic.md §1.6): it is the run's terminal event and is stored even when the run is at its
    event limit, so a full run can still be ended (one event over, once per stop)."""
    if not auto:
        await _check_capacity(db, run)
    if body.lap_type is not None:
        await _check_lap_type(db, run, body.lap_type)
    target = body.target
    if body.type == "reopen":
        await _check_reopen(db, run)
        if target is None:  # "the current terminal" (timers2.md §4.2): stored resolved
            target = await _terminal_id(db, run)
    effect = _decide(run, body)
    if body.type == "stop" and effect is None:  # a decided stop is never folded: its time can't hurt
        await _check_stop_at(db, run, at)
    event = _new_event(run.id, body, at, channel, decided=effect, target=target)
    if auto:
        event.auto = True
    db.add(event)
    await db.flush()
    run.revision += 1  # the one bump: a reopen, re-stop or revert adds none (timers2.md §4.5)
    was_open = run.status in OPEN
    if effect is not None:
        await _apply_decided(db, run, body, event, effect)
    else:
        await _apply_folded(db, run, body)
    await db.flush()
    result = await _result(db, run, body.id)
    reopened = body.type == "reopen" and not was_open and run.status in OPEN
    return Recorded(result, created=False, reopened=reopened, quiet=body.type == "mark")


@writer
async def record_server_stop(db: AsyncSession, run_id: UUID, at: datetime) -> Recorded | None:
    """Store the server's own stop of an open run (run-epic.md §1.6): an ordinary ``stop`` with a
    fresh id, ``source`` "auto" and ``auto`` true, which no client can send. None when the run
    isn't open any more (nothing is stored)."""
    run = await _resolve(db, run_id)
    if run is None or run.status not in OPEN:
        return None
    body = RunEventIn(id=uuid4(), type="stop", at=at, source="auto")
    return await _record(db, run, body, _ms(at), run.channel, auto=True)


@writer
async def auto_end(db: AsyncSession, run_id: UUID, *, at: datetime | None = None) -> Recorded | None:
    """End ``run_id`` if it is due (run-epic.md §1.6): under the feed lock, refold it, and when
    its timer has ``auto_end_ms``, it is running (never paused) and ``at`` (the server clock) has
    reached ``last_activity_at + auto_end_ms``, store the automatic stop, backdated to that
    instant. The stop is never later than the run's maximum length after its start event (the
    bound ``_check_stop_at`` and the fold put on any stop), so it can always be stored. None when
    it isn't due."""
    run = await _resolve(db, run_id)
    if run is None or run.status not in OPEN:
        return None
    version = await db.get_one(TopicVersion, run.topic_version_id)
    timer = entry_svc.version_timer(version)
    state = _fold(run, version, await _events(db, run.id))
    due_at = run_fold.auto_end_at(state, timer)
    if due_at is None or due_at > run_fold.to_ms(at or now()):
        return None
    start = await db.get(RunEvent, run.id)
    started_at = run_fold.to_ms(run.started_at if start is None else start.at)
    due_at = min(due_at, started_at + run_fold.MAX_RUN_MS)
    if state.last_activity_at is not None and due_at < state.last_activity_at:
        # The fold lets nothing happen past the maximum length, so this can't be reached; if it
        # is, a stop before the run's last activity would undo that activity on the next fold.
        log.warning("automatic end of run %s skipped: its last activity is past the run's limit", run.id)
        return None
    return await record_server_stop(db, run.id, run_fold.from_ms(due_at))  # joins this transaction


async def auto_end_candidates(db: AsyncSession) -> list[UUID]:
    """The running runs whose version's timer has ``auto_end_ms``: what a scheduler tick checks.
    Read outside the writer; :func:`auto_end` decides each one again under the lock."""
    rows = await db.execute(
        select(Run.id, TopicVersion.timer)
        .join(TopicVersion, TopicVersion.id == Run.topic_version_id)
        .where(Run.status == RunStatus.running)
        .order_by(Run.started_at, Run.id)
    )
    out = [run_id for run_id, timer in rows if isinstance(timer, dict) and timer.get("auto_end_ms")]
    await db.rollback()  # ends the read
    return out


async def auto_end_tick(db: AsyncSession, *, at: datetime | None = None) -> int:
    """One pass of the automatic end (run-epic.md §1.6), for the scheduler: every due run is
    stopped in its own transaction, then gets the pushes any stop gets. Returns how many
    ended.

    One run's failure never stops the others: it is logged (the run id and the error's type
    only: a database error's text carries the statement's values), the session is rolled back,
    and the pass carries on; the run is tried again on the next tick. A failed push leaves the
    run ended. Cancellation is not caught."""
    ended = 0
    for run_id in await auto_end_candidates(db):
        try:
            recorded = await auto_end(db, run_id, at=at)
        except Exception as exc:
            log.error("automatic end of run %s failed: %s", run_id, type(exc).__name__)
            await db.rollback()
            continue
        if recorded is None:
            continue
        ended += 1
        try:
            await after_run_event(run_id, recorded, None)
        except Exception as exc:
            log.error("pushes after the automatic end of run %s failed: %s", run_id, type(exc).__name__)
    return ended


async def _check_lap_type(db: AsyncSession, run: Run, lap_type: str) -> None:
    """A lap names a lap type of the run's version, or it is refused (run-epic.md §1.2): nothing
    is stored. A timer with no lap types takes none."""
    version = await db.get_one(TopicVersion, run.topic_version_id)
    if all(lap.key != lap_type for lap in entry_svc.version_timer(version).laps):
        raise InvalidRequest(
            f"'{lap_type}' is not a lap type of the run's version",
            [FieldIssue(loc=["lap_type"], message="not a lap type of the run's topic version")],
        )


async def _check_reopen(db: AsyncSession, run: Run) -> None:
    """A reopen of a run that isn't open, while the topic has another open run, is refused
    (``ux_runs_one_open``, timers2.md §4.2): nothing is stored, whether or not it would apply."""
    if run.status in OPEN:
        return  # the fold voids it (not_stopped)
    other = await db.scalar(
        select(Run.id).where(Run.topic_id == run.topic_id, Run.status.in_(OPEN), Run.id != run.id)
    )
    if other is not None:
        raise Conflict(
            "another run of this topic is open: stop or discard it first",
            [FieldIssue(loc=["type"], message=f"run '{other}' is open")],
        )


async def _replay(db: AsyncSession, run: Run, body: RunEventIn, at: datetime) -> RunEventResult:
    """The same event again: the current result, unless its content differs (§3.2)."""
    stored = await db.get(RunEvent, body.id, populate_existing=True)
    same = (
        stored is not None
        and stored.run_id == run.id
        and stored.type.value == body.type
        and run_fold.to_ms(stored.at) == run_fold.to_ms(at)
        and stored.seg == body.seg
        and stored.step == body.step
        and stored.pause_id == body.pause_id
        # A reopen sent without a target stored the one it resolved to (timers2.md §4.2): the
        # target as sent is compared, not the resolved one.
        and (None if stored.payload.get("target_resolved") else stored.target_id) == body.target
        and _ms_or_none(stored.to_at) == _ms_or_none(body.to)  # a move's new instant (lap-move.md §3.2)
        and (body.type != "start" or body.topic_id == run.topic_id)
        # The level-4 request fields (run-epic.md §1.1).
        and stored.lap_type == body.lap_type
        and stored.label == body.label
        and stored.kind == body.kind
        and stored.excluded == body.excluded
        and stored.gap == body.gap
    )
    if not same:
        raise EventConflict(
            f"event '{body.id}' was already recorded with different content",
            [FieldIssue(loc=["id"], message="already used by another event")],
        )
    return await _result(db, run, body.id)


async def _check_capacity(db: AsyncSession, run: Run) -> None:
    count = await db.scalar(select(func.count()).select_from(RunEvent).where(RunEvent.run_id == run.id))
    if (count or 0) >= MAX_RUN_EVENTS:
        raise RunTooManyEvents(f"the run already has {MAX_RUN_EVENTS} events")


async def _check_stop_at(db: AsyncSession, run: Run, at: datetime) -> None:
    """A stop before the start, or more than 7 days after it, is refused (§3.5, §5). Judged
    against the start event's own instant, as the fold judges a stop: ``runs.started_at`` follows
    a moved start (run-epic.md §1.5)."""
    start = await db.get(RunEvent, run.id)
    started_at = run.started_at if start is None else start.at
    if at < started_at:
        raise BeforeStart(
            "a stop can't be before the run's start",
            [FieldIssue(loc=["at"], message=f"must not be before {started_at.isoformat()}")],
        )
    if run_fold.to_ms(at) > run_fold.to_ms(started_at) + run_fold.MAX_RUN_MS:
        raise RunTooLong(
            "a run is at most 7 days long: discard it, or stop it earlier",
            [FieldIssue(loc=["at"], message="more than 7 days after the run's start")],
        )


def _new_event(
    run_id: UUID,
    body: RunEventIn,
    at: datetime,
    channel: Channel,
    *,
    decided: Effect | None = None,
    target: UUID | None = None,
) -> RunEvent:
    payload: dict[str, Any] = {}
    if body.type == "start":
        payload["version"] = body.version
    for name in ("answers", "notes", "meta"):
        if (value := getattr(body, name)) is not None:
            payload[name] = value
    if decided is not None:
        payload["effect"] = {"effect": decided[0], "reason": decided[1]}
    if body.type == "reopen" and body.target is None:
        payload["target_resolved"] = True  # sent without one: target_id is the server's choice
    return RunEvent(
        id=body.id,
        run_id=run_id,
        type=RunEventType(body.type),
        at=at,
        seg=body.seg,
        step=body.step,
        pause_id=body.pause_id,
        target_id=target if target is not None else body.target,
        to_at=None if body.to is None else _ms(body.to),  # truncated like `at` (lap-move.md §3.2)
        lap_type=body.lap_type,
        label=body.label,
        kind=body.kind,
        excluded=body.excluded,
        gap=body.gap,
        payload=payload,
        source=body.source or channel.value,
    )


# --- start and merge (§3.3, §4.5) ---------------------------------------------------------


async def _start(
    db: AsyncSession, run_id: UUID, body: RunEventIn, at: datetime, channel: Channel
) -> Recorded:
    assert body.topic_id is not None  # RunEventIn requires both for a start
    assert body.version is not None
    if await is_deleted(db, FeedKind.run, run_id):
        raise RunDeleted(f"run '{run_id}' was deleted with its topic")
    if await db.get(RunEvent, run_id) is not None:  # another run's tap already has this id
        raise EventConflict(
            f"event '{run_id}' was already recorded with different content",
            [FieldIssue(loc=["id"], message="already used by another event")],
        )
    if await db.get(Entry, run_id) is not None or await is_deleted(db, FeedKind.entry, run_id):
        raise IdConflict(
            f"'{run_id}' is the id of an entry", [FieldIssue(loc=["id"], message="already used by an entry")]
        )
    topic = await db.get(Topic, body.topic_id)
    if topic is None:
        raise NotFound(f"topic '{body.topic_id}' not found")
    if topic.status == TopicStatus.archived:
        raise TopicArchived(f"topic '{topic.slug}' is archived; unarchive it to start a run")
    version = await db.scalar(
        select(TopicVersion).where(TopicVersion.topic_id == topic.id, TopicVersion.version == body.version)
    )
    if version is None or version.timer is None:
        raise TopicNotTimed(
            f"version {body.version} of topic '{topic.slug}' is not timed",
            [FieldIssue(loc=["version"], message="not a timed version of the topic")],
        )
    if at < now() - timedelta(days=RUN_START_MAX_AGE_DAYS):
        raise InvalidRequest(
            "a run can't start more than 7 days ago",
            [FieldIssue(loc=["at"], message=f"must not be more than {RUN_START_MAX_AGE_DAYS} days ago")],
        )

    open_run = await db.scalar(select(Run).where(Run.topic_id == topic.id, Run.status.in_(OPEN)))
    if open_run is not None:  # merge: the new id becomes an alias of the open run
        await _check_capacity(db, open_run)
        db.add(RunAlias(id=run_id, run_id=open_run.id))
        db.add(_new_event(open_run.id, body, at, channel))
        await db.flush()
        open_run.revision += 1
        await _apply_folded(db, open_run, body)
        await db.flush()
        return Recorded(await _result(db, open_run, run_id), created=True)

    run = Run(
        id=run_id,
        topic_id=topic.id,
        topic_version_id=version.id,
        version=version.version,
        status=RunStatus.running,
        started_at=at,
        state={},
        source=body.source or channel.value,
        channel=channel,
        revision=1,
    )
    db.add(run)
    await db.flush()
    db.add(_new_event(run.id, body, at, channel))
    await db.flush()
    await _apply_folded(db, run, body)
    await db.flush()
    return Recorded(await _result(db, run, run_id), created=True)


# --- effects the server decides (§3.5 to §3.7, §4.4) --------------------------------------


def _carries_answers(body: RunEventIn) -> bool:
    return body.type == "finish" or (body.type == "stop" and body.answers is not None)


def _decide(run: Run, body: RunEventIn) -> Effect | None:
    """The effect of an event the fold doesn't decide; None when the fold does.

    Raises (nothing stored) when a finish's answers are invalid, or a finish reaches a run
    that hasn't stopped yet.
    """
    status = run.status
    if status == RunStatus.discarded:
        return ("void", "already_closed")
    if status == RunStatus.stopped and run.entry_id is None:
        return ("void", "entry_deleted")
    if status == RunStatus.stopped and run.edited:
        # The edit owns the times; answers are not times, so a finish still lands.
        return APPLIED if _carries_answers(body) else ("void", "run_edited")
    if body.type == "finish" and status in OPEN:
        raise RunOpen("the run hasn't stopped yet: send its stop first, then the answers")
    if _carries_answers(body) and status in (RunStatus.finishing, RunStatus.stopped):
        return APPLIED  # a second stop with answers is applied as a finish (§3.5)
    if body.type == "discard" and status == RunStatus.finishing:
        return APPLIED  # the stop was the fold's terminal; the server discards it (§3.7)
    return None


async def _apply_decided(
    db: AsyncSession, run: Run, body: RunEventIn, event: RunEvent, effect: Effect
) -> None:
    """Record a server-decided effect, and do what an applied one does. No refold."""
    run.state = {**run.state, "effects": {**run.state["effects"], str(event.id): _effect_json(effect)}}
    if effect != APPLIED:
        return
    if body.type == "discard":
        run.status = RunStatus.discarded
        run.state = {**run.state, "status": RunStatus.discarded.value}
        await _discard(db, run)
    elif run.status == RunStatus.finishing:
        version = await db.get_one(TopicVersion, run.topic_version_id)
        state = _fold(run, version, await _events(db, run.id))
        await _create_entry(db, run, version, state, body)
    else:  # stopped: patch the entry's answers, notes and meta (both maps merge by key)
        assert run.entry_id is not None
        meta = None
        if body.meta is not None:
            meta = {**(await db.get_one(Entry, run.entry_id, populate_existing=True)).meta, **body.meta}
        await entry_svc.update_entry(
            db, run.entry_id, EntryUpdate(answers=body.answers or {}, notes=body.notes, meta=meta)
        )


# --- the fold -----------------------------------------------------------------------------


def _effect_json(effect: Effect) -> dict[str, Any]:
    return {"effect": effect[0], "reason": effect[1]}


def _gap(e: RunEvent) -> run_fold.Gap | None:
    """A reopen's stored ``gap`` (run-epic.md §1.6): the column is text, the request model the
    only writer."""
    if e.gap is None:
        return None
    return "active" if e.gap == "active" else "pause"


def _fold_event(e: RunEvent) -> run_fold.Event:
    return run_fold.Event(
        id=str(e.id),
        type=e.type.value,
        at=run_fold.to_ms(e.at),
        seg=e.seg,
        step=e.step,
        pause_id=None if e.pause_id is None else str(e.pause_id),
        target=None if e.target_id is None else str(e.target_id),
        to=None if e.to_at is None else run_fold.to_ms(e.to_at),
        lap_type=e.lap_type,
        label=e.label,
        kind=e.kind,
        excluded=e.excluded,
        gap=_gap(e),
        auto=e.auto,
    )


def _fold(run: Run, version: TopicVersion, events: Sequence[RunEvent]) -> run_fold.RunState:
    return run_fold.fold(str(run.id), entry_svc.version_timer(version), [_fold_event(e) for e in events])


@writer
async def record_backdated_tap(
    db: AsyncSession,
    run_id: UUID,
    kind: run_backdate.BackdateKind,
    at: datetime,
    channel: Channel,
    *,
    lap_type: str | None = None,
) -> Recorded:
    """lap-move.md §2.4 (MCP): a ``kind`` tap at an explicit ``at`` earlier than now, checked
    and stored in one transaction under the feed lock, so no tap can land between the check
    and the write; the stored event (its ``seg`` included) is the checked one. A failed check
    stores nothing (``InvalidRequest``). On a run that isn't open, a lap or next is refused (as
    without ``at``) and a pause is stored unchecked, still in this transaction: a late tap on a
    stopped run, as before (timers2.md §3.6). ``lap_type`` (a lap only) is the type the lap
    names (run-epic.md §1.2); it changes no effect, so the check doesn't read it."""
    run = await _resolve(db, run_id)
    if run is None:
        raise NotFound(f"run '{run_id}' not found")
    if run.status not in OPEN:  # decided under this lock, written in this transaction
        if kind != "pause":
            raise InvalidRequest(f"the run is {run.status.value}: nothing is open to {kind}")
        body = RunEventIn(id=uuid4(), type="pause", at=at)
        return await record_event(db, run.id, body, channel)  # a late tap, as before
    version = await db.get_one(TopicVersion, run.topic_version_id)
    timer = entry_svc.version_timer(version)
    events = [_fold_event(e) for e in await _events(db, run.id)]
    state = run_fold.fold(str(run.id), timer, events)
    tap = run_backdate.candidate(kind, str(uuid4()), run_fold.to_ms(at), state)
    check = run_backdate.check_backdate(
        str(run.id), timer, events, tap, run_fold.to_ms(now()), require_offered=False
    )
    if not check.ok:
        raise InvalidRequest(_backdate_refusal(kind, check, run_backdate.backdate_floor(kind, state, events)))
    body = RunEventIn(id=UUID(tap.id), type=kind, at=run_fold.from_ms(tap.at), seg=tap.seg, lap_type=lap_type)
    return await record_event(db, run.id, body, channel)  # joins this transaction


def _backdate_refusal(kind: run_backdate.BackdateKind, check: run_backdate.Check, floor: int) -> str:
    if check.failure == "range":
        last = "pause or resume" if kind == "pause" else "lap, next or skip"
        after = run_fold.format_instant(floor)
        return f"`at` must be after {after} (the run's last {last}) and not later than now"
    if check.failure == "effect_changed":
        return f"`at` would change an existing event ({check.event_id}); pick a later time"
    return f"`at` would change the run's existing taps ({check.failure}); pick a later time"


def _state_json(run: Run, state: run_fold.RunState, events: Sequence[RunEvent]) -> dict[str, Any]:
    """The fold's state as stored and served: the run's status, and the server-decided
    effects over the fold's."""
    out = run_fold.state_json(state)
    out["status"] = run.status.value
    for e in events:
        if (decided := e.payload.get("effect")) is not None:
            out["effects"][str(e.id)] = decided
    return out


async def _apply_folded(db: AsyncSession, run: Run, body: RunEventIn) -> None:
    """Fold the run again with the new event, then follow its status (§4.4, timers2.md §4.1)."""
    version = await db.get_one(TopicVersion, run.topic_version_id)
    events = await _events(db, run.id)
    state = _fold(run, version, events)
    before = run.status
    run.started_at = run_fold.from_ms(state.started_at)  # a moved start (run-epic.md §1.5)
    if state.status in ("running", "paused") and before != RunStatus.discarded:
        # Open, or open again: a reopen of a stopped or finishing run. A stopped run keeps its
        # entry (as of the last stop); nothing is logged for it.
        run.status = RunStatus(state.status)
        run.ended_at = None
        run.state = _state_json(run, state, events)
        await log_change(db, FeedKind.run, FeedOp.upsert, run.id, run.topic_id)
        return
    run.state = _state_json(run, state, events)
    if before in OPEN and state.status == "stopped":
        if body.type == "discard":
            await _reverted(db, run, version, state)
        elif run.entry_id is not None:
            await _restopped(db, run, version, state, body)
        else:
            await _stopped(db, run, version, state, body)
    elif before in OPEN and state.status == "discarded":
        run.status = RunStatus.discarded
        run.state = _state_json(run, state, events)
        await _discard(db, run)
    elif before == RunStatus.stopped:
        await _merge_into_entry(db, run, version, state)
    else:  # finishing: the run item changed, and its end follows a moved stop (run-epic.md §1.5)
        if state.ended_at is not None:
            run.ended_at = run_fold.from_ms(state.ended_at)
        await log_change(db, FeedKind.run, FeedOp.upsert, run.id, run.topic_id)


async def _stopped(
    db: AsyncSession, run: Run, version: TopicVersion, state: run_fold.RunState, stop: RunEventIn
) -> None:
    """The open run's first stop (§3.5): an entry, or ``finishing`` when required answers
    are missing."""
    assert state.ended_at is not None
    run.ended_at = run_fold.from_ms(state.ended_at)
    if await is_deleted(db, FeedKind.entry, run.id):
        # Its entry was deleted while the run was open again (it had stopped before): delete is
        # gone for good, so it stops without one, and later events are void entry_deleted.
        run.status = RunStatus.stopped
        run.state = {**run.state, "status": run.status.value}
        await _close(db, run)
        return
    questions = parse_questions(version.questions)
    if stop.answers is None and any(q.required for q in questions):
        run.status = RunStatus.finishing
        run.state = {**run.state, "status": run.status.value}
        await log_change(db, FeedKind.run, FeedOp.upsert, run.id, run.topic_id)
        return
    await _create_entry(db, run, version, state, stop)


async def _create_entry(
    db: AsyncSession, run: Run, version: TopicVersion, state: run_fold.RunState, body: RunEventIn
) -> None:
    """The run's entry (§3.5): checked as ``createEntry`` checks one, except that an archived
    topic doesn't block it. Then the run is closed."""
    typed = validate_answers(parse_questions(version.questions), body.answers or {})
    timing = run_fold.project_timing(state, entry_svc.version_timer(version))
    assert state.ended_at is not None
    run_fold.check_timing(timing, captured_at=state.ended_at)  # T1 to T5: a guard on the fold
    stop = await _terminal_stop(db, run)
    db.add(
        Entry(
            id=run.id,
            topic_id=run.topic_id,
            topic_version_id=run.topic_version_id,
            version=run.version,
            source=run.source,
            channel=run.channel,
            captured_at=run_fold.from_ms(state.ended_at),
            notes=body.notes if body.notes is not None else stop.payload.get("notes", ""),
            meta=body.meta if body.meta is not None else stop.payload.get("meta", {}),
            timing=run_fold.timing_json(timing),
            answers=entry_svc.answer_rows(run.topic_id, typed),
        )
    )
    await db.flush()
    run.status = RunStatus.stopped
    run.entry_id = run.id
    run.ended_at = run_fold.from_ms(state.ended_at)
    run.state = {**run.state, "status": run.status.value}
    await log_change(db, FeedKind.entry, FeedOp.upsert, run.id, run.topic_id)  # before the run's delete
    await _close(db, run)


async def _restopped(
    db: AsyncSession, run: Run, version: TopicVersion, state: run_fold.RunState, body: RunEventIn
) -> None:
    """The stop after a reopen, on a run with an entry (timers2.md §4.1): the entry gets the new
    times and ``captured_at`` (T1), and the stop's answers, notes and meta as a finish merges
    them (required questions enforced: a 422 stores nothing). Never ``finishing``."""
    assert state.ended_at is not None
    assert run.entry_id is not None
    timing = run_fold.project_timing(state, entry_svc.version_timer(version))
    run_fold.check_timing(timing, captured_at=state.ended_at)  # T1 to T5: a guard on the fold
    entry = await db.get_one(Entry, run.entry_id, populate_existing=True)
    entry.timing = run_fold.timing_json(timing)
    entry.captured_at = run_fold.from_ms(state.ended_at)
    await db.flush()
    if body.answers is not None or body.notes is not None or body.meta is not None:
        meta = None if body.meta is None else {**entry.meta, **body.meta}
        # Bumps the revision once and logs the entry upsert.
        await entry_svc.update_entry(
            db, entry.id, EntryUpdate(answers=body.answers, notes=body.notes, meta=meta)
        )
    else:
        entry.revision += 1
        entry.updated_at = func.now()
        await log_change(db, FeedKind.entry, FeedOp.upsert, entry.id, entry.topic_id)
    run.status = RunStatus.stopped
    run.ended_at = run_fold.from_ms(state.ended_at)
    run.state = {**run.state, "status": run.status.value}
    await _close(db, run)  # after the entry's upsert


async def _reverted(db: AsyncSession, run: Run, version: TopicVersion, state: run_fold.RunState) -> None:
    """A discard after a reopen (timers2.md §4.1): the reopen is void ``reverted`` and the
    restored stop is the terminal again. With an entry the run is stopped again (the entry
    changes only if its timing did); a reopened finishing run, which has none, is discarded."""
    assert state.ended_at is not None
    if run.entry_id is None:
        run.status = RunStatus.discarded
        run.state = {**run.state, "status": run.status.value}
        await _discard(db, run)
        return
    await _merge_into_entry(db, run, version, state)  # before the run's delete
    run.status = RunStatus.stopped
    run.ended_at = run_fold.from_ms(state.ended_at)
    run.state = {**run.state, "status": run.status.value}
    await _close(db, run)


async def _terminal_id(db: AsyncSession, run: Run) -> UUID | None:
    """The run's current terminal stop, for a reopen sent without a target: None while the run
    is open or once it is discarded (the fold voids the reopen ``no_target``)."""
    if run.status not in (RunStatus.stopped, RunStatus.finishing):
        return None
    return (await _terminal_stop(db, run)).id


async def _terminal_stop(db: AsyncSession, run: Run) -> RunEvent:
    """The stop that closed the run: the fold's terminal (timers2.md §4.1). A state stored
    before fold v4 has no ``terminal_id``: then the first applied stop by arrival (v1)."""
    if (terminal := run.state.get("terminal_id")) is not None:
        stop = await db.get(RunEvent, UUID(terminal))
        if stop is not None and stop.type == RunEventType.stop:
            return stop
    effects = run.state["effects"]
    for e in await _events(db, run.id):
        if e.type == RunEventType.stop and effects.get(str(e.id), {}).get("effect") == "applied":
            return e
    raise AssertionError("a stopped run has no applied stop")


async def _close(db: AsyncSession, run: Run) -> None:
    """The run left the feed as an open run: stopped (its entry carries it on), and possibly
    reopened later. No tombstone: the row reserves the id (timers2.md §4.3)."""
    await log_change(db, FeedKind.run, FeedOp.delete, run.id, run.topic_id)


async def _discard(db: AsyncSession, run: Run) -> None:
    """The run is discarded: gone for good, so its id is tombstoned too (§2.4)."""
    await _close(db, run)
    await tombstone(db, FeedKind.run, run.id, run.topic_id)


async def _merge_into_entry(
    db: AsyncSession, run: Run, version: TopicVersion, state: run_fold.RunState
) -> None:
    """A late event on a stopped run (§4.4): when it changes the times, the entry gets them,
    and ``captured_at`` and the run's end follow a moved stop (T1, run-epic.md §1.5)."""
    projected = run_fold.project_timing(state, entry_svc.version_timer(version))
    run_fold.check_timing(projected, captured_at=state.ended_at)  # T1 to T5: a guard on the fold
    timing = run_fold.timing_json(projected)
    entry = await db.get_one(Entry, run.id, populate_existing=True)
    # Compared as the fold writes it: a timing stored before fold v6 lacks its fields, and a late
    # event that changes nothing must not rewrite it (run-epic.md §1.1).
    if entry.timing is not None and run_fold.timing_json(run_fold.timing_from_json(entry.timing)) == timing:
        return
    entry.timing = timing
    entry.captured_at = run_fold.from_ms(projected.ended_at)
    run.ended_at = entry.captured_at
    entry.revision += 1
    entry.updated_at = func.now()
    await log_change(db, FeedKind.entry, FeedOp.upsert, entry.id, entry.topic_id)


# --- after the response -------------------------------------------------------------------


async def after_run_event(path_id: UUID, recorded: Recorded, device: RunDevice | None) -> None:
    """Runs once the response is sent (the route's background task; MCP awaits it after the
    commit), outside the writer (§6): the Live Activity pushes (§10.3). Only an event that changed
    the run pushes: not a replay, not a void event, and not a mark (run-epic.md §1.3).
    ``path_id`` is the id the event was sent to; a start whose run is another (merged) created
    nothing, so it owes no push-to-start."""
    if recorded.replayed or recorded.quiet or recorded.result.event.effect != "applied":
        return
    run = recorded.result.run
    # An applied reopen is a start for push-to-start tokens (timers2.md §4.6, §8.3).
    created = (recorded.created and run.id == path_id) or recorded.reopened
    await live_activity.notify(run.id, run.topic_id, device, created=created)
