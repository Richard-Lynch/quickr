"""Feedback's read and triage side, shared by REST and MCP (docs/specs/feedback.md §9, §10).

Queries load only what the request needs: the ``feedback`` columns (``source_data`` only when asked),
one query for the page's screenshot metadata when ``screenshots`` is requested, one for the
crash logs when ``crash_log`` is. Only :func:`screenshot` ever reads image bytes.
"""

from __future__ import annotations

import base64
import binascii
import json
from collections.abc import Iterable, Sequence
from dataclasses import dataclass
from datetime import datetime
from typing import Any
from uuid import UUID

from sqlalchemy import Select, exists, select, tuple_
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import defer

from app.db import read_snapshot
from app.errors import InvalidRequest, NotFound
from app.models import (
    Feedback,
    FeedbackCrashLog,
    FeedbackKind,
    FeedbackScreenshot,
    FeedbackSourceName,
    FeedbackStatus,
)
from app.schemas import feedback as schemas
from app.schemas.base import FieldIssue
from app.schemas.feedback import (
    FeedbackBuild,
    FeedbackComment,
    FeedbackDevice,
    FeedbackInclude,
    FeedbackIngest,
    FeedbackOut,
    FeedbackPage,
    FeedbackReporter,
    FeedbackTriage,
    FeedbackUpdate,
    expand_include,
)
from app.schemas.feedback import (
    FeedbackCrashLog as CrashLogOut,
)
from app.schemas.feedback import (
    FeedbackScreenshot as ScreenshotOut,
)
from app.services.feed import writer

SUMMARY_MAX = 140
MAX_CURSOR_LENGTH = 200
EXTENSIONS = {"image/png": "png", "image/jpeg": "jpg", "image/heic": "heic", "image/webp": "webp"}


def summary(comment: str | None) -> str:
    """The first non-blank line, stripped, cut to ``SUMMARY_MAX`` code points (+ "…" when cut)."""
    for line in (comment or "").splitlines():
        stripped = line.strip()
        if stripped:
            return stripped if len(stripped) <= SUMMARY_MAX else stripped[:SUMMARY_MAX] + "…"
    return ""


def screenshot_path(feedback_id: UUID, index: int) -> str:
    return f"/api/v1/feedback/{feedback_id}/screenshots/{index}"


# --- cursors (§9.4) ----------------------------------------------------------------------------


def encode_cursor(submitted_at: datetime, feedback_id: UUID) -> str:
    raw = json.dumps([submitted_at.isoformat(), str(feedback_id)]).encode()
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def decode_cursor(cursor: str) -> tuple[datetime, UUID]:
    """The position a cursor names. Raises 422 ``invalid_request`` at ``["query", "cursor"]``."""
    try:
        if len(cursor) > MAX_CURSOR_LENGTH:
            raise ValueError("too long")
        raw = base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4))
        value = json.loads(raw)
        if not (isinstance(value, list) and len(value) == 2 and all(isinstance(v, str) for v in value)):
            raise ValueError("not a position")
        at = datetime.fromisoformat(value[0])
        if at.tzinfo is None:
            raise ValueError("naive time")
        return at, UUID(value[1])
    except (ValueError, binascii.Error, UnicodeDecodeError) as exc:
        issue = FieldIssue(loc=["query", "cursor"], message="not a cursor from a previous page")
        raise InvalidRequest("invalid cursor", [issue]) from exc


# --- reads ---------------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class _Extras:
    shots: dict[UUID, list[ScreenshotOut]]
    crash_logs: dict[UUID, tuple[str, bool]]


def _select(groups: frozenset[str]) -> Select[Feedback]:
    stmt = select(Feedback)
    if "source_data" not in groups:
        stmt = stmt.options(defer(Feedback.source_data))
    return stmt


async def _extras(db: AsyncSession, ids: Sequence[UUID], groups: frozenset[str]) -> _Extras:
    shots: dict[UUID, list[ScreenshotOut]] = {i: [] for i in ids}
    logs: dict[UUID, tuple[str, bool]] = {}
    if ids and "screenshots" in groups:
        rows = await db.execute(
            select(
                FeedbackScreenshot.feedback_id,
                FeedbackScreenshot.position,
                FeedbackScreenshot.width,
                FeedbackScreenshot.height,
                FeedbackScreenshot.content_type,
                FeedbackScreenshot.byte_size,
                FeedbackScreenshot.error,
                FeedbackScreenshot.data.is_not(None).label("available"),
            )
            .where(FeedbackScreenshot.feedback_id.in_(ids))
            .order_by(FeedbackScreenshot.feedback_id, FeedbackScreenshot.position)
        )
        for row in rows:
            shots[row.feedback_id].append(
                ScreenshotOut(
                    index=row.position,
                    available=row.available,
                    url=screenshot_path(row.feedback_id, row.position) if row.available else None,
                    width=row.width,
                    height=row.height,
                    content_type=row.content_type,
                    byte_size=row.byte_size,
                    error=row.error,
                )
            )
    if ids and "crash_log" in groups:
        rows = await db.execute(
            select(FeedbackCrashLog.feedback_id, FeedbackCrashLog.log_text, FeedbackCrashLog.truncated).where(
                FeedbackCrashLog.feedback_id.in_(ids)
            )
        )
        logs = {row.feedback_id: (row.log_text, row.truncated) for row in rows}
    return _Extras(shots=shots, crash_logs=logs)


def to_out(row: Feedback, groups: Iterable[str], extras: _Extras | None = None) -> FeedbackOut:
    """``row`` with the basics and the requested groups (every other group null)."""
    groups = frozenset(groups)
    out = FeedbackOut(
        id=row.id,
        source=FeedbackSourceName(row.source).value,
        kind=row.kind.value,
        submitted_at=row.submitted_at,
        status=row.status.value,
        summary=summary(row.comment),
    )
    if "comment" in groups:
        out.comment = FeedbackComment(text=row.comment)
    if "device" in groups:
        out.device = FeedbackDevice(
            model=row.device_model,
            family=row.device_family,
            platform=row.device_platform,
            app_platform=row.app_platform,
            os_version=row.os_version,
            architecture=row.architecture,
            locale=row.locale,
            time_zone=row.time_zone,
            connection_type=row.connection_type,
            paired_apple_watch=row.paired_apple_watch,
            battery_percent=row.battery_percent,
            screen_width_pt=row.screen_width_pt,
            screen_height_pt=row.screen_height_pt,
            app_uptime_ms=row.app_uptime_ms,
            disk_bytes_available=row.disk_bytes_available,
            disk_bytes_total=row.disk_bytes_total,
        )
    if "build" in groups:
        out.build = FeedbackBuild(
            app_version=row.app_version, build_number=row.build_number, bundle_id=row.build_bundle_id
        )
    if "reporter" in groups:
        out.reporter = FeedbackReporter(
            email=row.reporter_email, first_name=row.reporter_first_name, last_name=row.reporter_last_name
        )
    if "triage" in groups:
        out.triage = FeedbackTriage(note=row.note, issue_url=row.issue_url, updated_at=row.updated_at)
    if "screenshots" in groups:
        out.screenshots = extras.shots.get(row.id, []) if extras else []
    if "crash_log" in groups:
        log = extras.crash_logs.get(row.id) if extras else None
        out.crash_log = CrashLogOut(text=log[0] if log else None, truncated=log[1] if log else False)
    if "ingest" in groups:
        out.ingest = FeedbackIngest(
            source_id=row.source_id,
            received_at=row.received_at,
            ingest_state=row.ingest_state.value,
            ingest_error=row.ingest_error,
            webhook_event_id=row.webhook_event_id,
        )
    if "source_data" in groups:
        out.source_data = row.source_data
    return out


async def list_feedback(
    db: AsyncSession,
    *,
    include: list[FeedbackInclude] | None = None,
    statuses: list[schemas.FeedbackStatus] | None = None,
    source: schemas.FeedbackSourceName | None = None,
    kind: schemas.FeedbackKind | None = None,
    build: str | None = None,
    since: datetime | None = None,
    cursor: str | None = None,
    limit: int = 50,
) -> FeedbackPage:
    """Newest first (``submitted_at``, then ``id``), keyset-paginated."""
    groups = expand_include(include)
    position = decode_cursor(cursor) if cursor else None
    await read_snapshot(db)  # the page and its extras from one snapshot
    stmt = _select(groups)
    if statuses:
        stmt = stmt.where(Feedback.status.in_([FeedbackStatus(s) for s in statuses]))
    if source:
        stmt = stmt.where(Feedback.source == FeedbackSourceName(source).value)
    if kind:
        stmt = stmt.where(Feedback.kind == FeedbackKind(kind))
    if build is not None:
        stmt = stmt.where(Feedback.build_number == build)
    if since is not None:
        stmt = stmt.where(Feedback.submitted_at >= since)
    if position is not None:
        stmt = stmt.where(tuple_(Feedback.submitted_at, Feedback.id) < tuple_(*position))
    stmt = stmt.order_by(Feedback.submitted_at.desc(), Feedback.id.desc()).limit(limit + 1)
    rows = list((await db.scalars(stmt)).all())
    more = len(rows) > limit
    rows = rows[:limit]
    extras = await _extras(db, [r.id for r in rows], groups)
    last = rows[-1] if rows else None
    page = FeedbackPage(
        items=[to_out(r, groups, extras) for r in rows],
        next_cursor=encode_cursor(last.submitted_at, last.id) if more and last else None,
    )
    await db.rollback()  # (expires the rows: built from them first)
    return page


async def get_feedback(
    db: AsyncSession, feedback_id: UUID, include: list[FeedbackInclude] | None = None
) -> FeedbackOut:
    groups = expand_include(include)
    await read_snapshot(db)
    row = await db.scalar(_select(groups).where(Feedback.id == feedback_id))
    if row is None:
        await db.rollback()
        raise NotFound(f"feedback {feedback_id} not found")
    extras = await _extras(db, [row.id], groups)
    out = to_out(row, groups, extras)
    await db.rollback()
    return out


# --- triage (§9.5) ---------------------------------------------------------------------------------


@writer
async def update_feedback(db: AsyncSession, feedback_id: UUID, body: FeedbackUpdate) -> FeedbackOut:
    """Apply the fields present in ``body``. Writes no ``change_log`` row: feedback isn't in the
    feed. ``updated_at`` moves only when something changed. The only writer of ``issue_url``."""
    row = await db.scalar(
        select(Feedback)
        .options(defer(Feedback.source_data))
        .where(Feedback.id == feedback_id)
        .with_for_update()
    )
    if row is None:
        raise NotFound(f"feedback {feedback_id} not found")
    sent = body.model_fields_set
    changes: dict[str, Any] = {}
    if "status" in sent and body.status is not None:
        changes["status"] = FeedbackStatus(body.status)
    if "note" in sent:
        changes["note"] = body.note or None
    if "issue_url" in sent:
        changes["issue_url"] = body.issue_url
    changed = False
    for name, value in changes.items():
        if getattr(row, name) != value:
            setattr(row, name, value)
            changed = True
    if changed:
        await db.flush()
        await db.refresh(row, ["updated_at"])
    return to_out(row, {"triage"})


# --- image bytes (§9.6) -----------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class ScreenshotBytes:
    data: bytes
    content_type: str
    sha256: str
    filename: str


async def screenshot(db: AsyncSession, feedback_id: UUID, index: int) -> ScreenshotBytes:
    """One stored image, by primary key. 404 for an unknown feedback id or index, or an image
    that isn't available."""
    row = (
        await db.execute(
            select(
                FeedbackScreenshot.data,
                FeedbackScreenshot.content_type,
                FeedbackScreenshot.sha256,
                FeedbackScreenshot.error,
            ).where(FeedbackScreenshot.feedback_id == feedback_id, FeedbackScreenshot.position == index)
        )
    ).one_or_none()
    if row is None:
        known = await db.scalar(select(exists().where(Feedback.id == feedback_id)))
        await db.rollback()
        if not known:
            raise NotFound(f"feedback {feedback_id} not found")
        raise NotFound(f"feedback {feedback_id} has no screenshot {index}")
    await db.rollback()
    if row.data is None or row.content_type not in EXTENSIONS or row.sha256 is None:
        raise NotFound(f"feedback {feedback_id} screenshot {index} is not available ({row.error})")
    return ScreenshotBytes(
        data=row.data,
        content_type=row.content_type,
        sha256=row.sha256,
        filename=f"feedback-{feedback_id}-{index}.{EXTENSIONS[row.content_type]}",
    )
