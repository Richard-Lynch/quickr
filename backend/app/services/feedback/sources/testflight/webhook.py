"""App Store Connect's webhook (docs/specs/feedback.md §5): ``POST /api/v1/webhooks/app-store-connect``.

Not a client API: absent from ``openapi.json`` and exempt from the client-version check. It sits
behind its own Cloudflare Access path app (bypass for Apple's 17.0.0.0/8); here the HMAC of the
raw body is what authorises a delivery. The webhook only says "submission X was created": the
ingest fetches the record itself, after the 200 is sent (``BackgroundTasks``), and reconcile is
its retry.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import re
import time
from datetime import UTC, datetime
from typing import Annotated, Any

from fastapi import APIRouter, BackgroundTasks, Depends, Request
from fastapi.responses import JSONResponse
from sqlalchemy import select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_db, get_sessionmaker
from app.errors import FeedbackDisabled, InvalidPayload, InvalidSignature, PayloadTooLarge
from app.models import Feedback, FeedbackIngestState, FeedbackWebhookEvent
from app.services.feedback.sources.testflight import SOURCE, asc, monitoring, reconcile
from app.services.feedback.sources.testflight.asc import (
    AscAuthError,
    AscError,
    AscIncludeRejected,
    AscRateLimited,
    Kind,
)
from app.services.feedback.sources.testflight.ingest import ingest
from app.services.feedback.sources.testflight.monitoring import emit

log = logging.getLogger(__name__)

WEBHOOK_PATH = "/webhooks/app-store-connect"
MAX_BODY_BYTES = 64 * 1024
SIGNATURE_HEADER = "x-apple-signature"
# The payload's data.type (camelCase) -> the kind, and the instance type it must name.
EVENT_KINDS: dict[str, Kind] = {
    "betaFeedbackScreenshotSubmissionCreated": "screenshot",
    "betaFeedbackCrashSubmissionCreated": "crash",
}
THROTTLE_SECONDS = 60.0
THROTTLE_MAX_ENTRIES = 1000
_SIGNATURE = re.compile(r"hmacsha256=([0-9a-fA-F]{64})")

webhook_router = APIRouter()
Db = Annotated[AsyncSession, Depends(get_db)]


def verify_signature(secret: str, body: bytes, header: str | None) -> str | None:
    """None when ``header`` is a valid ``hmacsha256=<hex>`` of ``body``; else why not
    (``missing``, ``malformed``, ``mismatch``)."""
    if header is None:
        return "missing"
    match = _SIGNATURE.fullmatch(header.strip())
    if match is None:
        return "malformed"
    expected = hmac.new(secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
    return None if hmac.compare_digest(expected, match.group(1).lower()) else "mismatch"


class _Throttle:
    """When an ingest was last scheduled per ``asc_id`` (this process): a replayed body
    schedules at most one ingest a minute (§5.3)."""

    scheduled: dict[str, float] = {}

    @classmethod
    def allow(cls, asc_id: str) -> bool:
        now = time.monotonic()
        last = cls.scheduled.get(asc_id)
        if last is not None and now - last < THROTTLE_SECONDS:
            return False
        if len(cls.scheduled) >= THROTTLE_MAX_ENTRIES:
            cls.scheduled = {k: t for k, t in cls.scheduled.items() if now - t < THROTTLE_SECONDS}
        cls.scheduled[asc_id] = now
        return True


async def _read_body(request: Request) -> bytes:
    body = bytearray()
    async for chunk in request.stream():
        body += chunk
        if len(body) > MAX_BODY_BYTES:
            raise PayloadTooLarge(f"the body is over {MAX_BODY_BYTES} bytes")
    return bytes(body)


def _dict(value: object) -> dict[str, Any]:
    return value if isinstance(value, dict) else {}


def _str(value: object) -> str | None:
    return value if isinstance(value, str) and value else None


async def run_ingest(kind: Kind, asc_id: str, event_id: str) -> None:
    """The background ingest of one announced submission. Never raises: failures are logged and
    reconcile retries them."""
    client = asc.get_client()
    if client is None:
        return
    try:
        outcome = await ingest(get_sessionmaker(), client, kind, asc_id, event_id=event_id, source="webhook")
    except AscIncludeRejected:
        reconcile.request_run()  # already logged (include_rejected); the list endpoints include
        return
    except AscRateLimited as exc:
        emit(logging.WARNING, "feedback.rate_limited", remaining=exc.remaining)
        return
    except AscAuthError as exc:
        await monitoring.auth_failed(exc.status)
        return
    except AscError as exc:
        await monitoring.fetch_failed(
            asc_id=asc_id, kind=kind, stage="submission", http_status=exc.status, error=str(exc)
        )
        return
    except Exception as exc:
        log.exception("feedback %s: the webhook ingest failed", asc_id)
        await monitoring.fetch_failed(
            asc_id=asc_id, kind=kind, stage="submission", http_status=None, error=type(exc).__name__
        )
        return
    if outcome.result == "gone":
        await monitoring.fetch_failed(
            asc_id=asc_id, kind=kind, stage="submission", http_status=404, error="gone"
        )


@webhook_router.post(WEBHOOK_PATH, include_in_schema=False)
async def app_store_connect_webhook(request: Request, background: BackgroundTasks, db: Db) -> JSONResponse:
    """§5.1, in order: configured, size, signature, JSON, ping, submission events, the rest."""
    config = asc.get_config()
    if config is None or not config.webhook_secret:
        raise FeedbackDisabled("TestFlight feedback ingest is not configured on this server")
    body = await _read_body(request)
    cf_ip = request.headers.get("cf-connecting-ip") or "-"
    reason = verify_signature(config.webhook_secret, body, request.headers.get(SIGNATURE_HEADER))
    if reason is not None:
        await monitoring.signature_rejected(reason, cf_ip, len(body))
        raise InvalidSignature("the x-apple-signature header doesn't verify")
    await monitoring.set_setting(
        db, monitoring.WEBHOOK_ACTIVE_SINCE, datetime.now(UTC).isoformat(), only_if_missing=True
    )
    await db.commit()

    try:
        payload: Any = json.loads(body)
    except ValueError:
        raise InvalidPayload("the body is not JSON") from None
    data = payload.get("data") if isinstance(payload, dict) else None
    event_type = _str(data.get("type")) if isinstance(data, dict) else None
    if not isinstance(data, dict) or event_type is None:
        raise InvalidPayload("the body has no data.type")
    event_id = _str(data.get("id"))

    if "ping" in event_type.lower():
        emit(
            logging.INFO,
            "feedback.webhook_ping",
            event_id=event_id,
            event_type=event_type,
            cf_connecting_ip=cf_ip,
            client_ip=request.client.host if request.client else None,
        )
        monitoring.changed()
        return JSONResponse({"status": "pong"})

    kind = EVENT_KINDS.get(event_type)
    if kind is None:
        emit(
            logging.INFO,
            "feedback.webhook_ignored",
            event_id=event_id,
            event_type=event_type,
            cf_connecting_ip=cf_ip,
        )
        return JSONResponse({"status": "ignored"})

    instance = _dict(_dict(_dict(data.get("relationships")).get("instance")).get("data"))
    asc_id = _str(instance.get("id"))
    instance_type = instance.get("type")
    if event_id is None or asc_id is None:
        raise InvalidPayload("the event has no data.id or no instance id")
    if instance_type != asc.RESOURCE_TYPES[kind]:
        raise InvalidPayload(f"{event_type} names a {instance_type!r} instance")

    await db.execute(
        insert(FeedbackWebhookEvent)
        .values(event_id=event_id, source=SOURCE, source_id=asc_id, event_type=event_type)
        .on_conflict_do_nothing(index_elements=["event_id"])
    )
    state = await db.scalar(
        select(Feedback.ingest_state).where(Feedback.source == SOURCE, Feedback.source_id == asc_id)
    )
    await db.commit()
    emit(
        logging.INFO,
        "feedback.webhook_received",
        event_id=event_id,
        event_type=event_type,
        asc_id=asc_id,
        cf_connecting_ip=cf_ip,
    )
    if state in (FeedbackIngestState.complete, FeedbackIngestState.failed):
        return JSONResponse({"status": "duplicate"})
    client = asc.get_client()
    if client is not None and not client.by_id_include_supported:
        reconcile.request_run()  # the list endpoints document include; GET by id refused it
    elif _Throttle.allow(asc_id):
        background.add_task(run_ingest, kind, asc_id, event_id)
    return JSONResponse({"status": "accepted"})
