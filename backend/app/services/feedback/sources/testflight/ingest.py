"""One submission into the database (docs/specs/feedback.md §4). The webhook and reconcile share it,
so both paths produce identical rows.

The whole ingest of one ``asc_id`` holds a session-level advisory lock on a dedicated
connection that runs no transaction (:func:`submission_lock`), so the webhook and reconcile
never ingest the same submission at once; the unique ``asc_id`` stays the final guarantee.
Every network call happens before the store transaction opens: no transaction is ever open
during a download.

A row is ``partial`` when its crash log, its marketing version or a screenshot hit a retryable
failure; a retry (reconcile, §4.4) fills only what is missing and never replaces stored bytes.
Ingest never touches the triage fields (status, note, issue URL).
"""

from __future__ import annotations

import copy
import hashlib
import logging
import time
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime
from typing import Any, Literal
from uuid import UUID, uuid4

from sqlalchemy import exists, select, text, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from app.db import get_engine
from app.models import (
    Feedback,
    FeedbackCrashLog,
    FeedbackIngestState,
    FeedbackKind,
    FeedbackScreenshot,
    FeedbackWebhookEvent,
)
from app.services.feedback.sources.testflight import monitoring
from app.services.feedback.sources.testflight.asc import (
    STOP_ERRORS,
    AscClient,
    AscError,
    AscGone,
    AscIncludeRejected,
    Download,
    Kind,
)
from app.services.feedback.sources.testflight.monitoring import emit

log = logging.getLogger(__name__)

# The two-key advisory lock's first key, reserved for feedback ingest ("qkr" + 4).
LOCK_KEY = 0x716B7204
MAX_CRASH_LOG_CHARS = 2_000_000
MAX_ATTEMPTS = 10
MAX_ERROR_CHARS = 500

type Source = Literal["webhook", "reconcile"]
type DbFactory = async_sessionmaker[AsyncSession]

# Final screenshot errors: never retried.
FINAL_ERRORS = frozenset({"too_large", "unsupported_type"})


@dataclass(frozen=True, slots=True)
class IngestOutcome:
    """``stored``: a new row; ``retried``: a partial row updated; ``duplicate``: a complete or
    failed row already exists; ``gone``: Apple has no such submission; ``unmappable``: Apple's
    answer has no usable ``createdDate`` (nothing stored)."""

    result: Literal["stored", "retried", "duplicate", "gone", "unmappable"]
    state: FeedbackIngestState | None = None
    feedback_id: UUID | None = None
    missed: bool = False


# --- the lock ----------------------------------------------------------------------------------


@asynccontextmanager
async def submission_lock(asc_id: str) -> AsyncIterator[None]:
    """``pg_advisory_lock(LOCK_KEY, hashtext(asc_id))`` on a dedicated autocommit connection."""
    async with get_engine().connect() as raw_conn:
        conn = await raw_conn.execution_options(isolation_level="AUTOCOMMIT")
        params = {"key": LOCK_KEY, "asc_id": asc_id}
        await conn.execute(text("SELECT pg_advisory_lock(:key, hashtext(:asc_id))"), params)
        try:
            yield
        finally:
            try:
                await conn.execute(text("SELECT pg_advisory_unlock(:key, hashtext(:asc_id))"), params)
            except Exception:
                await conn.invalidate()  # closing the connection releases the lock


# --- images ----------------------------------------------------------------------------------

_HEIF_BRANDS = frozenset({b"heic", b"heix", b"mif1", b"msf1"})


def sniff(data: bytes) -> str | None:
    """The image type from the bytes' signature (§4.3), or None for anything else."""
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if len(data) >= 12 and data[4:8] == b"ftyp" and data[8:12] in _HEIF_BRANDS:
        return "image/heic"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


def redact_url(url: object) -> object:
    """A screenshot URL cut to its scheme, host and path: the query (the signature) and any
    fragment removed."""
    if not isinstance(url, str):
        return url
    return url.split("#", 1)[0].split("?", 1)[0]


# --- mapping (§4.2) ----------------------------------------------------------------------------

_STR_FIELDS = {
    "comment": "comment",
    "email": "tester_email",
    "buildBundleId": "build_bundle_id",
    "deviceModel": "device_model",
    "deviceFamily": "device_family",
    "devicePlatform": "device_platform",
    "appPlatform": "app_platform",
    "osVersion": "os_version",
    "architecture": "architecture",
    "locale": "locale",
    "timeZone": "time_zone",
    "connectionType": "connection_type",
    "pairedAppleWatch": "paired_apple_watch",
}
_INT_FIELDS = {
    "batteryPercentage": "battery_percent",
    "appUptimeInMilliseconds": "app_uptime_ms",
    "diskBytesAvailable": "disk_bytes_available",
    "diskBytesTotal": "disk_bytes_total",
    "screenWidthInPoints": "screen_width_pt",
    "screenHeightInPoints": "screen_height_pt",
}
_INT4_MAX = 2**31 - 1
_INT4_COLUMNS = frozenset({"battery_percent", "screen_width_pt", "screen_height_pt"})
_INT8_MAX = 2**63 - 1
_reported_fields: set[str] = set()


class MappingError(ValueError):
    """Apple's answer can't be stored (no usable ``createdDate``)."""


def _unexpected(name: str) -> None:
    if name not in _reported_fields:
        _reported_fields.add(name)
        emit(logging.WARNING, "feedback.unexpected_field", field=name)


def _clean(value: Any) -> Any:
    """Postgres text and jsonb can't hold NUL: replace it (recursively)."""
    if isinstance(value, str):
        return value.replace("\x00", "�")
    if isinstance(value, list):
        return [_clean(v) for v in value]
    if isinstance(value, dict):
        return {_clean(k): _clean(v) for k, v in value.items()}
    return value


def _str(attrs: dict[str, Any], name: str) -> str | None:
    value = attrs.get(name)
    if value is None:
        return None
    if isinstance(value, str):
        return value.replace("\x00", "\ufffd")
    _unexpected(name)
    return None


def _int(attrs: dict[str, Any], name: str, limit: int) -> int | None:
    value = attrs.get(name)
    if value is None:
        return None
    if isinstance(value, int) and not isinstance(value, bool) and -limit - 1 <= value <= limit:
        return value
    _unexpected(name)
    return None


def _dict(value: object) -> dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _related(resource: dict[str, Any], name: str) -> tuple[str, str] | None:
    rel = (resource.get("relationships") or {}).get(name)
    data = rel.get("data") if isinstance(rel, dict) else None
    if isinstance(data, dict) and isinstance(data.get("type"), str) and isinstance(data.get("id"), str):
        return data["type"], data["id"]
    return None


def _find(included: list[Any], ref: tuple[str, str] | None) -> dict[str, Any] | None:
    if ref is None:
        return None
    for item in included:
        if isinstance(item, dict) and (item.get("type"), item.get("id")) == ref:
            return item
    return None


@dataclass(slots=True)
class Shot:
    url: str | None
    width: int | None
    height: int | None
    expires: datetime | None


@dataclass(slots=True)
class Submission:
    """A submission mapped to columns (§4.2)."""

    columns: dict[str, Any]
    shots: list[Shot]
    build_id: str | None
    raw: dict[str, Any]
    # False for a GET by id without include (§3.2): the build and tester columns are unknown.
    has_included: bool = True


# Columns that come from the included build and tester.
_INCLUDED_COLUMNS = ("tester_first_name", "tester_last_name", "build_number")


def _parse_date(value: object) -> datetime | None:
    if not isinstance(value, str):
        return None
    try:
        parsed = datetime.fromisoformat(value)
    except ValueError:
        return None
    return parsed if parsed.tzinfo else None


def map_submission(kind: Kind, doc: dict[str, Any]) -> Submission:
    """Map Apple's document (``{"data": <resource>, "included": [...]}``) to columns. Raises
    :class:`MappingError` without a usable ``createdDate``."""
    resource = doc.get("data")
    if not isinstance(resource, dict):
        raise MappingError("no data")
    included: list[Any] = doc["included"] if isinstance(doc.get("included"), list) else []
    attrs = _dict(resource.get("attributes"))
    submitted_at = _parse_date(attrs.get("createdDate"))
    if submitted_at is None:
        raise MappingError("createdDate missing or unparsable")
    build_ref = _related(resource, "build")
    build = _find(included, build_ref if build_ref and build_ref[0] == "builds" else None)
    tester_ref = _related(resource, "tester")
    tester = _find(included, tester_ref if tester_ref and tester_ref[0] == "betaTesters" else None)
    build_attrs = _dict((build or {}).get("attributes"))
    tester_attrs = _dict((tester or {}).get("attributes"))

    columns: dict[str, Any] = {
        "kind": FeedbackKind(kind),
        "submitted_at": submitted_at,
        "tester_first_name": _str(tester_attrs, "firstName"),
        "tester_last_name": _str(tester_attrs, "lastName"),
        "build_number": _str(build_attrs, "version"),
        "asc_build_id": build_ref[1] if build_ref else None,
    }
    for name, column in _STR_FIELDS.items():
        columns[column] = _str(attrs, name)
    for name, column in _INT_FIELDS.items():
        columns[column] = _int(attrs, name, _INT4_MAX if column in _INT4_COLUMNS else _INT8_MAX)

    shots: list[Shot] = []
    screenshots = attrs.get("screenshots")
    if screenshots is not None and not isinstance(screenshots, list):
        _unexpected("screenshots")
        screenshots = None
    if kind == "screenshot":
        for entry in screenshots or []:
            item = entry if isinstance(entry, dict) else {}
            url = item.get("url")
            shots.append(
                Shot(
                    url=url if isinstance(url, str) else None,
                    width=_int(item, "width", _INT4_MAX),
                    height=_int(item, "height", _INT4_MAX),
                    expires=_parse_date(item.get("expirationDate")),
                )
            )

    data = copy.deepcopy(resource)
    raw_shots = (data.get("attributes") or {}).get("screenshots")
    if isinstance(raw_shots, list):
        for item in raw_shots:
            if isinstance(item, dict) and "url" in item:
                item["url"] = redact_url(item["url"])
    raw = _clean({"data": data, "included": [x for x in (build, tester) if x is not None]})
    return Submission(
        columns=columns,
        shots=shots,
        build_id=build_ref[1] if build_ref else None,
        raw=raw,
        has_included="included" in doc,
    )


# --- the pipeline (§4.1) ----------------------------------------------------------------------


@dataclass(slots=True)
class _Existing:
    id: UUID
    state: FeedbackIngestState
    attempts: int
    app_version: str | None
    has_crash_log: bool
    failed_shots: set[int]  # positions whose error is download_failed


async def _existing(db: AsyncSession, asc_id: str) -> _Existing | None:
    row = (
        await db.execute(
            select(Feedback.id, Feedback.ingest_state, Feedback.ingest_attempts, Feedback.app_version).where(
                Feedback.asc_id == asc_id
            )
        )
    ).one_or_none()
    if row is None:
        return None
    has_log = await db.scalar(select(exists().where(FeedbackCrashLog.feedback_id == row.id)))
    failed = await db.scalars(
        select(FeedbackScreenshot.position).where(
            FeedbackScreenshot.feedback_id == row.id, FeedbackScreenshot.error == "download_failed"
        )
    )
    return _Existing(
        id=row.id,
        state=row.ingest_state,
        attempts=row.ingest_attempts,
        app_version=row.app_version,
        has_crash_log=bool(has_log),
        failed_shots=set(failed.all()),
    )


@dataclass(slots=True)
class _ShotResult:
    data: bytes | None = None
    content_type: str | None = None
    error: str | None = None


@dataclass(slots=True)
class _Run:
    """One ingest's network state: the fresh URLs fetched once, the hosts seen."""

    client: AscClient
    kind: Kind
    asc_id: str
    hosts: set[str] = field(default_factory=set)
    fresh: list[Shot] | None = None
    refetched: bool = False

    async def fresh_shot(self, index: int) -> Shot | None:
        """The image at ``index`` from a new GET by id (once per ingest; §3.3)."""
        if not self.refetched:
            self.refetched = True
            try:
                doc = await self.client.submission(self.kind, self.asc_id, include=False)
                self.fresh = map_submission(self.kind, doc).shots
            except STOP_ERRORS:
                raise
            except (AscError, MappingError) as exc:
                await monitoring.fetch_failed(
                    asc_id=self.asc_id,
                    kind=self.kind,
                    stage="submission",
                    http_status=getattr(exc, "status", None),
                    error=f"refetch: {exc}",
                )
        if self.fresh is None or index >= len(self.fresh):
            return None
        return self.fresh[index]

    async def download(self, url: str) -> Download:
        result = await self.client.download(url)
        self.hosts.update(h for h in result.hosts if h != "-")
        return result

    async def screenshot(self, index: int, shot: Shot) -> _ShotResult:
        current: Shot | None = shot
        if shot.expires is not None and shot.expires <= datetime.now(UTC):
            current = await self.fresh_shot(index)
        result = Download(error="download_failed", reason="no_url")
        if current is not None and current.url:
            result = await self.download(current.url)
            if result.expired and current is shot:
                current = await self.fresh_shot(index)
                if current is not None and current.url:
                    result = await self.download(current.url)
        if result.data is not None:
            content_type = sniff(result.data)
            if content_type is None:
                await self._failed(index, "unsupported_type", None, None)
                return _ShotResult(error="unsupported_type")
            return _ShotResult(data=result.data, content_type=content_type)
        error = result.error or "download_failed"
        await self._failed(
            index, result.reason or error, result.status, result.hosts[-1] if result.hosts else None
        )
        return _ShotResult(error=error)

    async def _failed(self, index: int, reason: str, status: int | None, host: str | None) -> None:
        extra = {"host": host} if reason == "blocked_destination" else {}
        await monitoring.fetch_failed(
            asc_id=self.asc_id,
            kind=self.kind,
            stage="screenshot",
            http_status=status,
            error=reason,
            index=index,
            **extra,
        )


async def ingest(
    db_factory: DbFactory,
    client: AscClient,
    kind: Kind,
    asc_id: str,
    *,
    resource: dict[str, Any] | None = None,
    event_id: str | None = None,
    source: Source = "webhook",
) -> IngestOutcome:
    """Ingest one submission. ``resource`` is reconcile's list item (``{"data", "included"}``);
    without it the submission is fetched by id.

    Raises :data:`~app.services.feedback.sources.testflight.asc.STOP_ERRORS` (the caller reports them),
    :class:`AscIncludeRejected` for a new submission when Apple refuses ``include`` (the caller
    requests a reconcile run), and :class:`AscError` when the submission itself can't be fetched
    (nothing is stored). Every other failure is recorded on the row (``partial``).
    """
    started = time.monotonic()
    async with submission_lock(asc_id):
        async with db_factory() as db:
            existing = await _existing(db, asc_id)
            await db.rollback()
        if existing is not None and existing.state != FeedbackIngestState.partial:
            return IngestOutcome("duplicate", existing.state, existing.id)

        doc = resource or await _fetch(db_factory, client, kind, asc_id, existing)
        if isinstance(doc, IngestOutcome):
            return doc
        try:
            sub = map_submission(kind, doc)
        except MappingError as exc:
            await monitoring.fetch_failed(
                asc_id=asc_id, kind=kind, stage="map", http_status=None, error=str(exc)
            )
            if existing is not None:
                await _record_attempt(db_factory, existing, "map")
            return IngestOutcome("unmappable")

        run = _Run(client, kind, asc_id)
        errors, crash_log = await _fetch_details(run, sub, existing)
        wanted = range(len(sub.shots)) if existing is None else sorted(existing.failed_shots)
        shots: dict[int, _ShotResult] = {}
        for index in wanted:
            if index < len(sub.shots):
                shots[index] = await run.screenshot(index, sub.shots[index])
        still_failed = [i for i in wanted if i not in shots or shots[i].error == "download_failed"]
        if still_failed:
            errors.append("screenshot " + ",".join(map(str, still_failed)))

        state = FeedbackIngestState.partial if errors else FeedbackIngestState.complete
        attempts = existing.attempts + 1 if existing else 1
        if state == FeedbackIngestState.partial and attempts >= MAX_ATTEMPTS:
            state = FeedbackIngestState.failed
        error_text = "; ".join(errors)[:MAX_ERROR_CHARS] or None

        async with db_factory() as db:
            try:
                if existing is None:
                    feedback_id, missed = await _insert(
                        db, asc_id, sub, shots, crash_log, state, error_text, event_id, source
                    )
                else:
                    feedback_id, missed = existing.id, False
                    await _update(db, existing, sub, shots, crash_log, state, error_text, attempts)
                await db.commit()
            except IntegrityError:
                await db.rollback()
                log.exception("feedback %s: stored twice despite the lock (a bug)", asc_id)
                return IngestOutcome("duplicate")

    fields: dict[str, Any] = {
        "asc_id": asc_id,
        "kind": kind,
        "screenshots": len(sub.shots),
        "image_hosts": ",".join(sorted(run.hosts)),
        "source": source,
        "state": state.value,
        "duration_ms": int((time.monotonic() - started) * 1000),
    }
    if state == FeedbackIngestState.complete:
        emit(logging.INFO, "feedback.ingested", **fields)
    else:
        emit(logging.WARNING, "feedback.ingest_partial", **fields, error=error_text)
    monitoring.changed()
    return IngestOutcome("stored" if existing is None else "retried", state, feedback_id, missed)


async def _fetch(
    db_factory: DbFactory, client: AscClient, kind: Kind, asc_id: str, existing: _Existing | None
) -> dict[str, Any] | IngestOutcome:
    """The submission by id, or the outcome when there is none to store.

    A new submission's fetch failure propagates (nothing is stored). A retry's is one more
    attempt on the row: ``gone`` makes it ``failed``, anything else counts towards
    ``MAX_ATTEMPTS``. A retry refetches without ``include`` once Apple has refused it (§3.2).
    """
    try:
        try:
            return await client.submission(kind, asc_id)
        except AscIncludeRejected:
            if existing is None:
                raise
            return await client.submission(kind, asc_id, include=False)
    except AscGone:
        if existing is None:
            return IngestOutcome("gone")
        await _record_attempt(db_factory, existing, "gone", final=True)
        return IngestOutcome("gone", FeedbackIngestState.failed, existing.id)
    except STOP_ERRORS:
        raise
    except AscError as exc:
        if existing is None:
            raise
        await monitoring.fetch_failed(
            asc_id=asc_id, kind=kind, stage="submission", http_status=exc.status, error=str(exc)
        )
        state = await _record_attempt(db_factory, existing, "submission")
        return IngestOutcome("retried", state, existing.id)


async def _fetch_details(
    run: _Run, sub: Submission, existing: _Existing | None
) -> tuple[list[str], str | None]:
    """The crash log (crashes) and the marketing version, unless the row has them. Returns the
    retryable failures and the crash log (None: none fetched, or Apple no longer has it)."""
    errors: list[str] = []
    crash_log: str | None = None
    if run.kind == "crash" and not (existing and existing.has_crash_log):
        try:
            crash_log = await run.client.crash_log(run.asc_id)  # None: past Apple's 120 days
        except STOP_ERRORS:
            raise
        except AscError as exc:
            errors.append("crash_log")
            await monitoring.fetch_failed(
                asc_id=run.asc_id, kind=run.kind, stage="crash_log", http_status=exc.status, error=str(exc)
            )
    if sub.build_id and not (existing and existing.app_version):
        try:
            sub.columns["app_version"] = await run.client.app_version(sub.build_id)
        except STOP_ERRORS:
            raise
        except AscError as exc:
            errors.append("app_version")
            await monitoring.fetch_failed(
                asc_id=run.asc_id, kind=run.kind, stage="app_version", http_status=exc.status, error=str(exc)
            )
    return errors, crash_log


def _screenshot_values(result: _ShotResult) -> dict[str, Any]:
    if result.data is not None:
        return {
            "data": result.data,
            "content_type": result.content_type,
            "byte_size": len(result.data),
            "sha256": hashlib.sha256(result.data).hexdigest(),
            "error": None,
        }
    return {"data": None, "content_type": None, "byte_size": None, "sha256": None, "error": result.error}


def _crash_log_row(feedback_id: UUID, text_: str) -> FeedbackCrashLog:
    text_ = _clean(text_)
    return FeedbackCrashLog(
        feedback_id=feedback_id,
        log_text=text_[:MAX_CRASH_LOG_CHARS],
        truncated=len(text_) > MAX_CRASH_LOG_CHARS,
    )


async def _insert(
    db: AsyncSession,
    asc_id: str,
    sub: Submission,
    shots: dict[int, _ShotResult],
    crash_log: str | None,
    state: FeedbackIngestState,
    error_text: str | None,
    event_id: str | None,
    source: Source,
) -> tuple[UUID, bool]:
    feedback_id = uuid4()
    missed = False
    if source == "reconcile":
        missed = await _is_missed(db, asc_id, sub.columns["submitted_at"])
        if event_id is None:  # announced, but its ingest failed: keep the announcing event
            event_id = await db.scalar(
                select(FeedbackWebhookEvent.event_id)
                .where(FeedbackWebhookEvent.asc_id == asc_id)
                .order_by(FeedbackWebhookEvent.received_at)
                .limit(1)
            )
    db.add(
        Feedback(
            id=feedback_id,
            asc_id=asc_id,
            raw=sub.raw,
            ingest_state=state,
            ingest_error=error_text,
            webhook_event_id=event_id,
            missed_delivery=missed,
            **sub.columns,
        )
    )
    await db.flush()
    for index, shot in enumerate(sub.shots):
        result = shots.get(index) or _ShotResult(error="download_failed")
        db.add(
            FeedbackScreenshot(
                feedback_id=feedback_id,
                position=index,
                width=shot.width,
                height=shot.height,
                **_screenshot_values(result),
            )
        )
    if crash_log is not None:
        db.add(_crash_log_row(feedback_id, crash_log))
    await db.flush()
    return feedback_id, missed


async def _update(
    db: AsyncSession,
    existing: _Existing,
    sub: Submission,
    shots: dict[int, _ShotResult],
    crash_log: str | None,
    state: FeedbackIngestState,
    error_text: str | None,
    attempts: int,
) -> None:
    columns = dict(sub.columns)
    if not sub.has_included:  # fetched without include: keep the stored build, tester and raw
        for name in _INCLUDED_COLUMNS:
            columns.pop(name, None)
    else:
        columns["raw"] = sub.raw
    await db.execute(
        update(Feedback)
        .where(Feedback.id == existing.id)
        .values(ingest_state=state, ingest_error=error_text, ingest_attempts=attempts, **columns)
    )
    for index, result in shots.items():
        if result.error == "download_failed":
            continue
        values = _screenshot_values(result)
        shot = sub.shots[index]
        await db.execute(
            update(FeedbackScreenshot)
            .where(
                FeedbackScreenshot.feedback_id == existing.id,
                FeedbackScreenshot.position == index,
                FeedbackScreenshot.error == "download_failed",  # stored bytes are never replaced
            )
            .values(width=shot.width, height=shot.height, **values)
        )
    if crash_log is not None and not existing.has_crash_log:
        db.add(_crash_log_row(existing.id, crash_log))
    await db.flush()


async def _record_attempt(
    db_factory: DbFactory, existing: _Existing, error: str, *, final: bool = False
) -> FeedbackIngestState:
    """A retry that stored nothing new: one more attempt, ``failed`` when ``final`` or the last."""
    attempts = existing.attempts + 1
    state = FeedbackIngestState.partial
    if final or attempts >= MAX_ATTEMPTS:
        state = FeedbackIngestState.failed
    async with db_factory() as db:
        await db.execute(
            update(Feedback)
            .where(Feedback.id == existing.id)
            .values(ingest_state=state, ingest_error=error, ingest_attempts=attempts)
        )
        await db.commit()
    return state


async def _is_missed(db: AsyncSession, asc_id: str, submitted_at: datetime) -> bool:
    """§6.3: the webhook is expected, the backfill is done, the item is newer than both, and no
    webhook event announced it (read in the store transaction)."""
    if not await monitoring.webhook_expected(db):
        return False
    active = monitoring.parse_instant(await monitoring.get_setting(db, monitoring.WEBHOOK_ACTIVE_SINCE))
    backfill = monitoring.parse_instant(await monitoring.get_setting(db, monitoring.BACKFILL_COMPLETED_AT))
    if active is None or backfill is None or submitted_at < max(active, backfill):
        return False
    announced = await db.scalar(select(exists().where(FeedbackWebhookEvent.asc_id == asc_id)))
    return not announced
