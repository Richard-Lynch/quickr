"""The reconcile job (docs/specs/feedback.md §6): the safety net behind the webhook.

Every ``feedback_reconcile_interval_seconds`` (first 30 s after startup) a run lists both kinds
of submission newest first and ingests whatever is missing, retries ``partial`` rows, and does
the missed-delivery accounting (§6.3). A run holds a session-level advisory lock
(``RECONCILE_LOCK_ID``) on a dedicated connection that runs no transaction: never the feed lock
(every write takes that one) and never a transaction-scoped lock (a run makes network calls
for minutes).

Normally a run stops listing once a page holds a known item older than the 48-hour overlap; a
full sweep (the first run after startup, then once a day) walks every page, up to
``MAX_PAGES``. The first full sweep is the backfill; until it completes nothing is ever counted
as missed.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import time
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from typing import Any

from sqlalchemy import select, text, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db import get_engine, get_sessionmaker
from app.models import Feedback, FeedbackIngestState, FeedbackWebhookEvent
from app.services.feedback.sources.testflight import SOURCE, asc, monitoring
from app.services.feedback.sources.testflight.asc import (
    STOP_ERRORS,
    AscAuthError,
    AscClient,
    AscError,
    AscRateLimited,
    Kind,
    allowed_next_link,
)
from app.services.feedback.sources.testflight.ingest import MAX_ATTEMPTS, DbFactory, ingest
from app.services.feedback.sources.testflight.monitoring import emit, emit_exception

log = logging.getLogger(__name__)

# "qkr" + 3: the due-reminder scheduler has + 1, the feed writer + 2, ingest's two-key lock + 4.
RECONCILE_LOCK_ID = 0x716B7203
FIRST_RUN_DELAY_SECONDS = 30.0
OVERLAP = timedelta(hours=48)
GRACE = timedelta(minutes=10)
FULL_SWEEP_EVERY = timedelta(hours=24)
MAX_PAGES = 400
MAX_RETRIES_PER_RUN = 20
MAX_LOGGED_MISSES = 20
REQUEST_MIN_INTERVAL_SECONDS = 60.0
KINDS: tuple[Kind, ...] = ("screenshot", "crash")


class ListingCut(Exception):
    """A list page's ``links.next`` isn't on Apple's API host: the listing ends, the run fails."""


@dataclass(slots=True)
class RunResult:
    full_sweep: bool = False
    success: bool = False
    listed: int = 0
    ingested: int = 0
    retried: int = 0
    deferred: int = 0
    failed: int = 0
    pages: int = 0
    missed: int = 0
    missed_asc_ids: list[str] = field(default_factory=list)
    streak: int = 0

    @property
    def found(self) -> int:
        """New rows the run stored."""
        return self.ingested


@asynccontextmanager
async def _try_lock() -> AsyncIterator[bool]:
    async with get_engine().connect() as raw_conn:
        conn = await raw_conn.execution_options(isolation_level="AUTOCOMMIT")
        locked = bool(await conn.scalar(text("SELECT pg_try_advisory_lock(:id)"), {"id": RECONCILE_LOCK_ID}))
        try:
            yield locked
        finally:
            if locked:
                try:
                    await conn.execute(text("SELECT pg_advisory_unlock(:id)"), {"id": RECONCILE_LOCK_ID})
                except Exception:
                    await conn.invalidate()  # closing the connection releases the lock


def _created(item: dict[str, Any]) -> datetime | None:
    attrs = item.get("attributes")
    value = attrs.get("createdDate") if isinstance(attrs, dict) else None
    if not isinstance(value, str):
        return None
    try:
        parsed = datetime.fromisoformat(value)
    except ValueError:
        return None
    return parsed if parsed.tzinfo else None


class Reconciler:
    """Reconcile runs for one client. It remembers whether a full sweep completed since startup."""

    def __init__(self, client: AscClient, db_factory: DbFactory | None = None) -> None:
        self.client = client
        self.db_factory = db_factory or get_sessionmaker()
        self.swept_since_start = False

    async def run(self, *, now: datetime | None = None) -> RunResult | None:
        """One run; None when another process holds the lock (the run is skipped)."""
        async with _try_lock() as locked:
            if not locked:
                log.info("feedback reconcile: another process holds the lock; skipping this run")
                return None
            return await self._run(now or datetime.now(UTC))

    async def _run(self, started_at: datetime) -> RunResult:
        t0 = time.monotonic()
        result = RunResult()
        async with self.db_factory() as db:
            last_sweep = monitoring.parse_instant(
                await monitoring.get_setting(db, monitoring.LAST_FULL_SWEEP_AT)
            )
            backfill_done = await monitoring.get_setting(db, monitoring.BACKFILL_COMPLETED_AT) is not None
            await db.rollback()
        result.full_sweep = (
            not self.swept_since_start or last_sweep is None or started_at - last_sweep >= FULL_SWEEP_EVERY
        )
        attempted: set[str] = set()
        swept = result.full_sweep
        try:
            for kind in KINDS:
                reached_end = await self._list(kind, started_at, result, attempted, backfill_done)
                swept = swept and reached_end
            await self._retry_partials(result, attempted)
            result.success = True
        except AscRateLimited as exc:
            emit(logging.WARNING, "feedback.rate_limited", remaining=exc.remaining)
        except AscAuthError as exc:
            await monitoring.auth_failed(exc.status)
        except ListingCut:
            pass  # logged as feedback.fetch_failed error=bad_next_link
        except AscError as exc:  # a list page failed
            await monitoring.fetch_failed(
                asc_id=None, kind=None, stage="list", http_status=exc.status, error=str(exc)
            )
        except Exception:
            emit_exception("feedback.reconcile_failed")
        await self._finish(result, started_at, swept and result.success)
        emit(
            logging.INFO,
            "feedback.reconcile_finished",
            full_sweep=result.full_sweep,
            listed=result.listed,
            ingested=result.ingested,
            retried=result.retried,
            deferred=result.deferred,
            failed=result.failed,
            pages=result.pages,
            duration_ms=int((time.monotonic() - t0) * 1000),
            success=result.success,
        )
        await monitoring.write_metrics()
        return result

    async def _states(self, db: AsyncSession, ids: list[str]) -> dict[str, tuple[FeedbackIngestState, int]]:
        rows = await db.execute(
            select(Feedback.source_id, Feedback.ingest_state, Feedback.ingest_attempts).where(
                Feedback.source == SOURCE, Feedback.source_id.in_(ids)
            )
        )
        return {row.source_id: (row.ingest_state, row.ingest_attempts) for row in rows}

    async def _list(
        self, kind: Kind, started_at: datetime, result: RunResult, attempted: set[str], backfill_done: bool
    ) -> bool:
        """List ``kind`` newest first and ingest what's missing. True when it walked every page
        (or hit the page cap); False after the incremental stop. Raises :class:`ListingCut` on a
        ``links.next`` outside Apple's API (already logged): the run fails."""
        next_url: str | None = None
        for _page in range(MAX_PAGES):
            doc = await self.client.list_page(kind, next_url)
            result.pages += 1
            items = [i for i in doc.get("data") or [] if isinstance(i, dict) and isinstance(i.get("id"), str)]
            included = doc.get("included") if isinstance(doc.get("included"), list) else []
            ids = [i["id"] for i in items]
            async with self.db_factory() as db:
                states = await self._states(db, ids)
                announced = set(
                    (
                        await db.scalars(
                            select(FeedbackWebhookEvent.source_id).where(
                                FeedbackWebhookEvent.source == SOURCE, FeedbackWebhookEvent.source_id.in_(ids)
                            )
                        )
                    ).all()
                )
                await db.rollback()
            stop = False
            for item in items:
                result.listed += 1
                asc_id: str = item["id"]
                if asc_id in attempted:
                    continue
                created = _created(item)
                state, attempts = states.get(asc_id, (None, 0))
                if state in (FeedbackIngestState.complete, FeedbackIngestState.failed):
                    if created is not None and created < started_at - OVERLAP:
                        stop = True
                    continue
                if state == FeedbackIngestState.partial and attempts >= MAX_ATTEMPTS:
                    continue
                if (
                    state is None
                    and backfill_done
                    and asc_id not in announced
                    and created is not None
                    and created > started_at - GRACE
                ):
                    result.deferred += 1  # a delivery may still be in flight
                    continue
                attempted.add(asc_id)
                await self._ingest(kind, asc_id, {"data": item, "included": included}, result)
            if stop and not result.full_sweep:
                return False
            link = (doc.get("links") or {}).get("next") if isinstance(doc.get("links"), dict) else None
            if not link:
                return True
            if not (isinstance(link, str) and allowed_next_link(link)):
                await monitoring.fetch_failed(
                    asc_id=None, kind=kind, stage="list", http_status=None, error="bad_next_link"
                )
                raise ListingCut(kind)
            next_url = link
        # A deliberate limit (§6.2): the history past it isn't imported, and the sweep still counts.
        emit(logging.WARNING, "feedback.reconcile_capped", kind=kind, pages=MAX_PAGES)
        return True

    async def _ingest(
        self, kind: Kind, asc_id: str, resource: dict[str, Any] | None, result: RunResult
    ) -> None:
        try:
            outcome = await ingest(
                self.db_factory, self.client, kind, asc_id, resource=resource, source="reconcile"
            )
        except STOP_ERRORS:
            raise
        except AscError as exc:
            result.failed += 1
            await monitoring.fetch_failed(
                asc_id=asc_id, kind=kind, stage="submission", http_status=exc.status, error=str(exc)
            )
            return
        if outcome.result == "stored":
            result.ingested += 1
        elif outcome.result == "retried":
            result.retried += 1
        elif outcome.result in ("gone", "unmappable"):
            result.failed += 1

    async def _retry_partials(self, result: RunResult, attempted: set[str]) -> None:
        async with self.db_factory() as db:
            stmt = (
                select(Feedback.source_id, Feedback.kind)
                .where(
                    Feedback.source == SOURCE,
                    Feedback.ingest_state == FeedbackIngestState.partial,
                    Feedback.ingest_attempts < MAX_ATTEMPTS,
                )
                .order_by(Feedback.submitted_at, Feedback.id)
            )
            if attempted:
                stmt = stmt.where(Feedback.source_id.not_in(attempted))
            rows = (await db.execute(stmt.limit(MAX_RETRIES_PER_RUN))).all()
            await db.rollback()
        for asc_id, kind in rows:
            attempted.add(asc_id)
            await self._ingest(kind.value, asc_id, None, result)

    async def _finish(self, result: RunResult, started_at: datetime, swept: bool) -> None:
        """Persist the run: the sweep and backfill marks, the misses (each counted exactly once,
        by the first completed run after it was stored), the streak and ``feedback.last_run``."""
        async with self.db_factory() as db:
            now = datetime.now(UTC)
            streak = 0
            if result.success:
                if swept:
                    await monitoring.set_setting(db, monitoring.LAST_FULL_SWEEP_AT, started_at.isoformat())
                    await monitoring.set_setting(
                        db, monitoring.BACKFILL_COMPLETED_AT, started_at.isoformat(), only_if_missing=True
                    )
                    self.swept_since_start = True
                # A delivery that arrived while reconcile was storing the item (after its check)
                # still counts as delivered: the webhook doesn't take the ingest lock.
                announced = select(FeedbackWebhookEvent.event_id).where(
                    FeedbackWebhookEvent.source == Feedback.source,
                    FeedbackWebhookEvent.source_id == Feedback.source_id,
                )
                await db.execute(
                    update(Feedback)
                    .where(
                        Feedback.source == SOURCE,
                        Feedback.missed_delivery,
                        Feedback.missed_counted_at.is_(None),
                        announced.exists(),
                    )
                    .values(missed_delivery=False, updated_at=Feedback.updated_at)
                )
                missed = (
                    await db.scalars(
                        update(Feedback)
                        .where(
                            Feedback.source == SOURCE,
                            Feedback.missed_delivery,
                            Feedback.missed_counted_at.is_(None),
                        )
                        .values(missed_counted_at=now, updated_at=Feedback.updated_at)
                        .returning(Feedback.source_id)
                    )
                ).all()
                result.missed, result.missed_asc_ids = len(missed), sorted(missed)
                if missed:
                    await monitoring.add_to_counter(db, monitoring.MISSED_ITEMS, len(missed))
                previous = monitoring.parse_int(await monitoring.get_setting(db, monitoring.MISSED_STREAK))
                streak = previous + 1 if missed else 0
            result.streak = streak
            await monitoring.set_setting(db, monitoring.MISSED_STREAK, str(streak))
            last_run = {
                "ended_at": now.isoformat(),
                "success": result.success,
                "found": result.found,
                "missed": result.missed,
            }
            await monitoring.set_setting(db, monitoring.LAST_RUN, json.dumps(last_run))
            expected = await monitoring.webhook_expected(db)
            backfill_done = await monitoring.get_setting(db, monitoring.BACKFILL_COMPLETED_AT) is not None
            await db.commit()
        emit(
            logging.WARNING if result.missed else logging.INFO,
            "feedback.reconcile_found",
            found=result.found,
            missed=result.missed,
            missed_asc_ids=",".join(result.missed_asc_ids[:MAX_LOGGED_MISSES]),
            webhook_expected=expected,
            backfill_done=backfill_done,
            streak=streak,
            full_sweep=result.full_sweep,
            success=result.success,
        )


# --- the loop (§6.1) ---------------------------------------------------------------------------


class _Loop:
    wake: asyncio.Event | None = None
    last_requested = float("-inf")


def request_run() -> None:
    """Wake the loop early (the webhook, when Apple refuses ``include`` on a GET by id), at most
    once per ``REQUEST_MIN_INTERVAL_SECONDS``. A no-op when the loop isn't running."""
    wake = _Loop.wake
    if wake is None:
        return
    now = time.monotonic()
    if now - _Loop.last_requested >= REQUEST_MIN_INTERVAL_SECONDS:
        _Loop.last_requested = now
        wake.set()


async def _sleep(wake: asyncio.Event, seconds: float) -> None:
    with contextlib.suppress(TimeoutError):
        await asyncio.wait_for(wake.wait(), seconds)
    wake.clear()


async def run_forever(
    client: AscClient, interval_seconds: float, first_delay: float = FIRST_RUN_DELAY_SECONDS
) -> None:
    """Run forever. Errors are logged (``feedback.reconcile_failed``) and never stop the loop."""
    wake = _Loop.wake = asyncio.Event()
    reconciler = Reconciler(client)
    await _sleep(wake, first_delay)
    while True:
        try:
            await reconciler.run()
        except asyncio.CancelledError:
            raise
        except Exception:
            emit_exception("feedback.reconcile_failed")
        await _sleep(wake, interval_seconds)


@asynccontextmanager
async def lifespan(_app: Any) -> AsyncIterator[None]:
    """App lifespan: the metrics file, and the reconcile loop when the scheduler is enabled and
    ingest is configured. The configuration is read (and any problem logged) at startup."""
    settings = get_settings()
    client = asc.get_client()
    task: asyncio.Task[None] | None = None
    async with monitoring.metrics_lifespan():
        if settings.scheduler_enabled and client is not None:
            task = asyncio.create_task(
                run_forever(client, settings.feedback_reconcile_interval_seconds),
                name="quickr-feedback-reconcile",
            )
        try:
            yield
        finally:
            if task is not None:
                task.cancel()
                with contextlib.suppress(asyncio.CancelledError):
                    await task
            _Loop.wake = None
            await asc.reset()
