"""Feedback's log events, persisted counters and metrics file (docs/specs/feedback.md §6.3, §8).

Log lines start with a stable event name followed by ``key=value`` pairs, and carry the same
fields as ``extra={"event": …, …}`` (:func:`emit`), so a JSON formatter can emit them as fields
without changing the rules that match the event name.

The four counters live in ``app_settings`` (:func:`bump`): they only ever increase and survive
restarts. ``quickr_feedback.prom`` (:func:`write_metrics`) is a view of persisted state, read
from Postgres at write time, for the textfile collector; it is written only when
``QUICKR_FEEDBACK_METRICS_DIR`` is set.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import os
import re
import time
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from sqlalchemy import func, select, text
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db import get_sessionmaker
from app.models import AppSetting, Feedback, FeedbackIngestState
from app.services.feedback.sources.testflight import SOURCE

log = logging.getLogger("app.services.feedback")

# app_settings keys (§6.3, §8.2).
WEBHOOK_ACTIVE_SINCE = "feedback.webhook_active_since"
BACKFILL_COMPLETED_AT = "feedback.backfill_completed_at"
LAST_FULL_SWEEP_AT = "feedback.last_full_sweep_at"
MISSED_STREAK = "feedback.reconcile_missed_streak"
LAST_RUN = "feedback.last_run"
MISSED_ITEMS = "feedback.missed_items_total"
FETCH_FAILURES = "feedback.fetch_failures_total"
SIGNATURE_REJECTIONS = "feedback.signature_rejections_total"
AUTH_FAILURES = "feedback.auth_failures_total"
COUNTERS = (MISSED_ITEMS, FETCH_FAILURES, SIGNATURE_REJECTIONS, AUTH_FAILURES)

METRICS_FILE = "quickr_feedback.prom"
# Every series names its source; the selectors in the alerts match with or without it.
LABELS = '{source="testflight"}'
DEBOUNCE_SECONDS = 10.0
HEARTBEAT_SECONDS = 300.0

_PLAIN = re.compile(r'[^\s"=]+')


def _fmt(value: object) -> str:
    if value is None:
        return "-"
    if isinstance(value, bool):
        return "true" if value else "false"
    s = str(value)
    return s if _PLAIN.fullmatch(s) else json.dumps(s, ensure_ascii=False)


def emit(level: int, event: str, **fields: Any) -> None:
    """Log ``event k=v …`` with the same fields in ``extra``."""
    line = event + "".join(f" {k}={_fmt(v)}" for k, v in fields.items())
    log.log(level, "%s", line, extra={"event": event, **fields})


def emit_exception(event: str) -> None:
    """Log ``event`` at error level with the current exception's traceback."""
    log.error("%s", event, exc_info=True, extra={"event": event})


# --- app_settings ---------------------------------------------------------------------------


async def get_setting(db: AsyncSession, key: str) -> str | None:
    return await db.scalar(select(AppSetting.value).where(AppSetting.key == key))


async def set_setting(db: AsyncSession, key: str, value: str, *, only_if_missing: bool = False) -> None:
    """Upsert one key, in the caller's transaction."""
    stmt = insert(AppSetting).values(key=key, value=value)
    if only_if_missing:
        await db.execute(stmt.on_conflict_do_nothing(index_elements=["key"]))
    else:
        await db.execute(stmt.on_conflict_do_update(index_elements=["key"], set_={"value": value}))


def parse_instant(value: str | None) -> datetime | None:
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(value)
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=UTC)


async def add_to_counter(db: AsyncSession, key: str, n: int = 1) -> None:
    """``key += n`` in the caller's transaction (created at 0)."""
    await db.execute(
        text(
            "INSERT INTO app_settings (key, value) VALUES (:key, :n) ON CONFLICT (key) "
            "DO UPDATE SET value = (app_settings.value::bigint + :inc)::text"
        ),
        {"key": key, "n": str(n), "inc": n},
    )


async def bump(key: str) -> None:
    """``key += 1`` in a short transaction of its own; a database error is logged, never raised."""
    try:
        async with get_sessionmaker()() as db:
            await add_to_counter(db, key)
            await db.commit()
    except Exception as exc:
        log.warning("could not count %s: %s: %s", key, type(exc).__name__, exc)
        return
    changed()


# --- counted events -----------------------------------------------------------------------


async def fetch_failed(**fields: Any) -> None:
    """``feedback.fetch_failed`` (asc_id, kind, stage, http_status, error), counted."""
    row = {k: fields.get(k) for k in ("asc_id", "kind", "stage", "http_status", "error")}
    row.update({k: v for k, v in fields.items() if k not in row})
    emit(logging.WARNING, "feedback.fetch_failed", **row)
    await bump(FETCH_FAILURES)


async def auth_failed(status: int | None) -> None:
    emit(logging.ERROR, "feedback.auth_failed", status=status)
    await bump(AUTH_FAILURES)


async def signature_rejected(reason: str, cf_connecting_ip: str, size: int) -> None:
    emit(
        logging.WARNING,
        "feedback.signature_rejected",
        reason=reason,
        cf_connecting_ip=cf_connecting_ip,
        bytes=size,
    )
    await bump(SIGNATURE_REJECTIONS)


# --- the metrics file (§8.2) -------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class _Metric:
    name: str
    kind: str
    help: str


_METRICS = (
    _Metric("quickr_feedback_metrics_written_timestamp_seconds", "gauge", "When this file was written."),
    _Metric("quickr_feedback_ingest_configured", "gauge", "1 when feedback ingest is configured."),
    _Metric("quickr_feedback_webhook_expected", "gauge", "1 when the App Store Connect webhook is expected."),
    _Metric("quickr_feedback_backfill_completed", "gauge", "1 once the first full sweep completed."),
    _Metric(
        "quickr_feedback_reconcile_last_run_timestamp_seconds",
        "gauge",
        "When the last reconcile run ended (0: never).",
    ),
    _Metric(
        "quickr_feedback_reconcile_last_run_success",
        "gauge",
        "1 if the last reconcile run completed, else 0.",
    ),
    _Metric("quickr_feedback_reconcile_last_run_found", "gauge", "New feedback rows the last run stored."),
    _Metric("quickr_feedback_reconcile_last_run_missed", "gauge", "Missed deliveries the last run counted."),
    _Metric(
        "quickr_feedback_reconcile_missed_consecutive_runs",
        "gauge",
        "Consecutive completed runs that each counted a miss.",
    ),
    _Metric("quickr_feedback_missed_items_total", "counter", "Missed webhook deliveries ever counted."),
    _Metric("quickr_feedback_fetch_failures_total", "counter", "feedback.fetch_failed events ever."),
    _Metric(
        "quickr_feedback_signature_rejections_total", "counter", "feedback.signature_rejected events ever."
    ),
    _Metric("quickr_feedback_auth_failures_total", "counter", "feedback.auth_failed events ever."),
    _Metric("quickr_feedback_partial_items", "gauge", "Feedback rows in the partial ingest state."),
)


def parse_int(value: str | None) -> int:
    try:
        return int(value or 0)
    except ValueError:
        return 0


def _number(value: float) -> str:
    return str(int(value)) if float(value).is_integer() else f"{value:.3f}"


async def webhook_expected(db: AsyncSession) -> bool:
    """§6.3: the webhook secret is configured and a signed delivery has arrived."""
    from app.services.feedback.sources.testflight import asc

    config = asc.get_config()
    if config is None or not config.webhook_enabled:
        return False
    return await get_setting(db, WEBHOOK_ACTIVE_SINCE) is not None


async def render(db: AsyncSession, now: float | None = None) -> str:
    """The metrics file's text, read from Postgres."""
    from app.services.feedback.sources.testflight import asc

    rows = await db.execute(select(AppSetting.key, AppSetting.value).where(AppSetting.key.like("feedback.%")))
    stored = {row.key: row.value for row in rows}
    partial = await db.scalar(
        select(func.count())
        .select_from(Feedback)
        .where(Feedback.source == SOURCE, Feedback.ingest_state == FeedbackIngestState.partial)
    )
    try:
        last_run = json.loads(stored.get(LAST_RUN) or "{}")
    except ValueError:
        last_run = {}
    if not isinstance(last_run, dict):
        last_run = {}
    ended = parse_instant(last_run.get("ended_at") if isinstance(last_run.get("ended_at"), str) else None)
    values: dict[str, float] = {
        "quickr_feedback_metrics_written_timestamp_seconds": time.time() if now is None else now,
        "quickr_feedback_ingest_configured": int(asc.get_config() is not None),
        "quickr_feedback_webhook_expected": int(await webhook_expected(db)),
        "quickr_feedback_backfill_completed": int(BACKFILL_COMPLETED_AT in stored),
        "quickr_feedback_reconcile_last_run_timestamp_seconds": ended.timestamp() if ended else 0,
        "quickr_feedback_reconcile_last_run_success": int(bool(last_run.get("success"))),
        "quickr_feedback_reconcile_last_run_found": parse_int(str(last_run.get("found", 0))),
        "quickr_feedback_reconcile_last_run_missed": parse_int(str(last_run.get("missed", 0))),
        "quickr_feedback_reconcile_missed_consecutive_runs": parse_int(stored.get(MISSED_STREAK)),
        "quickr_feedback_missed_items_total": parse_int(stored.get(MISSED_ITEMS)),
        "quickr_feedback_fetch_failures_total": parse_int(stored.get(FETCH_FAILURES)),
        "quickr_feedback_signature_rejections_total": parse_int(stored.get(SIGNATURE_REJECTIONS)),
        "quickr_feedback_auth_failures_total": parse_int(stored.get(AUTH_FAILURES)),
        "quickr_feedback_partial_items": partial or 0,
    }
    lines: list[str] = []
    for metric in _METRICS:
        lines += [
            f"# HELP {metric.name} {metric.help}",
            f"# TYPE {metric.name} {metric.kind}",
            f"{metric.name}{LABELS} {_number(values[metric.name])}",
        ]
    return "\n".join(lines) + "\n"


async def write_metrics(now: float | None = None) -> bool:
    """Write ``quickr_feedback.prom`` atomically (a temp file in the same directory, then
    ``os.replace``). False when no directory is configured or the write failed (logged)."""
    directory = get_settings().feedback_metrics_dir
    if not directory:
        return False
    try:
        async with get_sessionmaker()() as db:
            content = await render(db, now)
            await db.rollback()
        target = Path(directory) / METRICS_FILE
        temp = Path(directory) / f".{METRICS_FILE}.{os.getpid()}"
        await asyncio.to_thread(_write_atomically, temp, target, content)
    except Exception as exc:
        emit(logging.WARNING, "feedback.metrics_write_failed", error=f"{type(exc).__name__}: {exc}")
        return False
    return True


def _write_atomically(temp: Path, target: Path, content: str) -> None:
    try:
        with open(temp, "w", encoding="utf-8") as f:
            f.write(content)
        os.chmod(temp, 0o644)
        os.replace(temp, target)
    finally:
        with contextlib.suppress(FileNotFoundError):
            temp.unlink()


class _Debounce:
    """At most one write per ``DEBOUNCE_SECONDS`` after a change, always followed by a trailing
    write (values are read at write time, so a pending write covers later changes)."""

    last_write = 0.0
    pending: asyncio.Task[None] | None = None


def changed() -> None:
    """A counter or the run state changed: schedule a (debounced) metrics write."""
    if not get_settings().feedback_metrics_dir:
        return
    if _Debounce.pending is not None and not _Debounce.pending.done():
        return
    try:
        _Debounce.pending = asyncio.get_running_loop().create_task(_debounced_write())
    except RuntimeError:  # no event loop (a script): nothing to schedule
        return


async def _debounced_write() -> None:
    delay = _Debounce.last_write + DEBOUNCE_SECONDS - time.monotonic()
    if delay > 0:
        await asyncio.sleep(delay)
    _Debounce.last_write = time.monotonic()
    await write_metrics()


async def _heartbeat() -> None:
    while True:
        await write_metrics()
        await asyncio.sleep(HEARTBEAT_SECONDS)


@asynccontextmanager
async def metrics_lifespan() -> AsyncIterator[None]:
    """Writes the file at startup and every ``HEARTBEAT_SECONDS`` while the app runs (only with a
    metrics directory)."""
    task: asyncio.Task[None] | None = None
    if get_settings().feedback_metrics_dir:
        task = asyncio.create_task(_heartbeat(), name="quickr-feedback-metrics")
    try:
        yield
    finally:
        for t in (task, _Debounce.pending):
            if t is not None and not t.done():
                t.cancel()
                with contextlib.suppress(asyncio.CancelledError):
                    await t
        _Debounce.pending = None
