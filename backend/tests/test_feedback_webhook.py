"""The App Store Connect webhook (docs/specs/feedback.md §5)."""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
from typing import Any

import httpx
import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import AppSetting, Feedback, FeedbackWebhookEvent
from app.services.feedback.sources.testflight import asc, monitoring, reconcile
from app.services.feedback.sources.testflight.asc import AscConfig
from tests.conftest import AscOn
from tests.fake_asc import WEBHOOK_SECRET, FakeAsc, fixture

PATH = "/webhooks/app-store-connect"
SID = "AD8JvKbr0BK0Cj9OnM6WO6I"


def sign(body: bytes, secret: str = WEBHOOK_SECRET) -> str:
    return "hmacsha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()


async def deliver(
    client: httpx.AsyncClient,
    payload: Any,
    *,
    signature: str | None = None,
    headers: dict[str, str] | None = None,
) -> httpx.Response:
    body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
    sent = {"content-type": "application/json", "cf-connecting-ip": "17.58.1.2", **(headers or {})}
    sent["x-apple-signature"] = sign(body) if signature is None else signature
    return await client.post(PATH, content=body, headers=sent)


async def count(db: AsyncSession, model: Any) -> int:
    return int(await db.scalar(select(func.count()).select_from(model)) or 0)


def test_apple_documented_vector() -> None:
    from app.services.feedback.sources.testflight.webhook import verify_signature

    digest = "7f062172b01cb00b53ca068614674a3d982a34062a0f5d37687d5e3377e54657"
    assert hmac.new(b"This is my secret", b"Hello, World!", hashlib.sha256).hexdigest() == digest
    assert verify_signature("This is my secret", b"Hello, World!", f"hmacsha256={digest}") is None
    assert verify_signature("This is my secret", b"Hello, World!", f"  hmacsha256={digest.upper()} ") is None
    assert verify_signature("This is my secret", b"Hello, World!", None) == "missing"
    assert verify_signature("This is my secret", b"Hello, World!", f"sha256={digest}") == "malformed"
    assert verify_signature("This is my secret", b"Hello, World?", f"hmacsha256={digest}") == "mismatch"


async def test_created_stores_the_row(
    bare_client: httpx.AsyncClient, db: AsyncSession, fake_asc: AscOn
) -> None:
    fake_asc.fake.add(fixture("screenshot_submission.json"))
    r = await deliver(bare_client, fixture("webhook_screenshot_created.json"))
    assert r.status_code == 200
    assert r.json() == {"status": "accepted"}
    row = await db.scalar(select(Feedback).where(Feedback.source_id == SID))  # the background task ran
    assert row is not None
    assert row.webhook_event_id == "c0ffee00-0000-4000-8000-000000000001"
    assert await count(db, FeedbackWebhookEvent) == 1
    assert await monitoring.get_setting(db, monitoring.WEBHOOK_ACTIVE_SINCE) is not None
    # The same delivery again: one row, and "duplicate".
    again = await deliver(bare_client, fixture("webhook_screenshot_created.json"))
    assert again.json() == {"status": "duplicate"}
    assert await count(db, Feedback) == 1
    assert await count(db, FeedbackWebhookEvent) == 1


async def test_crash_created(bare_client: httpx.AsyncClient, db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.add(fixture("crash_submission.json"))
    r = await deliver(bare_client, fixture("webhook_crash_created.json"))
    assert r.json() == {"status": "accepted"}
    assert await count(db, Feedback) == 1


async def test_replay_for_a_missing_submission_is_throttled(
    bare_client: httpx.AsyncClient, db: AsyncSession, fake_asc: AscOn
) -> None:
    payload = fixture("webhook_screenshot_created.json")  # Apple doesn't know it: nothing stored
    assert (await deliver(bare_client, payload)).json() == {"status": "accepted"}
    assert (await deliver(bare_client, payload)).json() == {"status": "accepted"}
    assert len(fake_asc.fake.api_requests(f"/betaFeedbackScreenshotSubmissions/{SID}")) == 1
    assert await count(db, Feedback) == 0


@pytest.mark.parametrize(
    ("signature", "reason"),
    [("", "malformed"), ("hmacsha256=zz", "malformed"), ("hmacsha256=" + "0" * 64, "mismatch")],
)
async def test_bad_signatures(
    bare_client: httpx.AsyncClient,
    db: AsyncSession,
    fake_asc: AscOn,
    caplog: Any,
    signature: str,
    reason: str,
) -> None:
    r = await deliver(bare_client, fixture("webhook_ping.json"), signature=signature)
    assert r.status_code == 401
    assert r.json()["code"] == "invalid_signature"
    assert f"feedback.signature_rejected reason={reason} cf_connecting_ip=17.58.1.2" in caplog.text
    assert WEBHOOK_SECRET not in caplog.text
    assert await monitoring.get_setting(db, monitoring.SIGNATURE_REJECTIONS) == "1"
    assert await monitoring.get_setting(db, monitoring.WEBHOOK_ACTIVE_SINCE) is None


async def test_missing_signature_and_changed_body(bare_client: httpx.AsyncClient, fake_asc: AscOn) -> None:
    body = json.dumps(fixture("webhook_ping.json")).encode()
    r = await bare_client.post(PATH, content=body)
    assert r.status_code == 401
    tampered = body.replace(b"webhookPingCreated", b"webhookPingCreatex")
    r = await bare_client.post(PATH, content=tampered, headers={"x-apple-signature": sign(body)})
    assert r.status_code == 401


async def test_uppercase_hex_accepted(bare_client: httpx.AsyncClient, fake_asc: AscOn) -> None:
    body = json.dumps(fixture("webhook_ping.json")).encode()
    r = await deliver(bare_client, body, signature=sign(body).upper().replace("HMACSHA256=", "hmacsha256="))
    assert r.status_code == 200


async def test_ping(bare_client: httpx.AsyncClient, db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    caplog.set_level(logging.INFO, "app.services.feedback")
    r = await deliver(bare_client, fixture("webhook_ping.json"))
    assert r.json() == {"status": "pong"}
    assert (
        "feedback.webhook_ping event_id=c0ffee00-0000-4000-8000-0000000000ff event_type=webhookPingCreated "
        "cf_connecting_ip=17.58.1.2 client_ip="
    ) in caplog.text
    assert await count(db, FeedbackWebhookEvent) == 0
    assert await monitoring.get_setting(db, monitoring.WEBHOOK_ACTIVE_SINCE) is not None


async def test_unknown_type_is_ignored(
    bare_client: httpx.AsyncClient, db: AsyncSession, fake_asc: AscOn
) -> None:
    payload = {"data": {"type": "appStoreVersionStateUpdated", "id": "e1"}}
    r = await deliver(bare_client, payload)
    assert r.json() == {"status": "ignored"}
    assert await count(db, FeedbackWebhookEvent) == 0


@pytest.mark.parametrize(
    "payload",
    [
        b"not json",
        [1, 2],
        {"data": {}},
        {"data": {"type": "betaFeedbackScreenshotSubmissionCreated", "id": "e1"}},
        {
            "data": {
                "type": "betaFeedbackScreenshotSubmissionCreated",
                "relationships": {
                    "instance": {"data": {"type": "betaFeedbackScreenshotSubmissions", "id": "A"}}
                },
            }
        },
        {
            "data": {
                "type": "betaFeedbackScreenshotSubmissionCreated",
                "id": "e1",
                "relationships": {"instance": {"data": {"type": "betaFeedbackCrashSubmissions", "id": "A"}}},
            }
        },
    ],
)
async def test_invalid_payloads(bare_client: httpx.AsyncClient, fake_asc: AscOn, payload: Any) -> None:
    r = await deliver(bare_client, payload)
    assert r.status_code == 400
    assert r.json()["code"] == "invalid_payload"


async def test_too_large(bare_client: httpx.AsyncClient, fake_asc: AscOn) -> None:
    body = b"x" * (64 * 1024 + 1)
    r = await deliver(bare_client, body)
    assert r.status_code == 413
    assert r.json()["code"] == "payload_too_large"


async def test_disabled(bare_client: httpx.AsyncClient, monkeypatch: pytest.MonkeyPatch) -> None:
    r = await deliver(bare_client, fixture("webhook_ping.json"))
    assert r.status_code == 503
    assert r.json()["code"] == "feedback_disabled"
    fake = FakeAsc.create()
    config: AscConfig = fake.config(secret=None)  # ingest configured, no secret
    monkeypatch.setattr(asc, "get_config", lambda: config)
    r = await deliver(bare_client, fixture("webhook_ping.json"))
    assert r.status_code == 503


async def test_include_rejected_requests_a_reconcile_run(
    bare_client: httpx.AsyncClient, fake_asc: AscOn, monkeypatch: pytest.MonkeyPatch
) -> None:
    requested: list[bool] = []
    monkeypatch.setattr(reconcile, "request_run", lambda: requested.append(True))
    fake_asc.fake.add(fixture("screenshot_submission.json"))
    fake_asc.fake.reject_include_by_id = True
    await deliver(bare_client, fixture("webhook_screenshot_created.json"))
    assert requested == [True]
    assert fake_asc.client.by_id_include_supported is False
    # Afterwards a delivery doesn't fetch by id at all.
    before = len(fake_asc.fake.requests)
    payload = fixture("webhook_screenshot_created.json")
    payload["data"]["id"] = "another-event"
    assert (await deliver(bare_client, payload)).json() == {"status": "accepted"}
    assert len(fake_asc.fake.requests) == before
    assert requested == [True, True]


async def test_not_refused_for_an_outdated_client_header(
    bare_client: httpx.AsyncClient, fake_asc: AscOn
) -> None:
    r = await deliver(
        bare_client, fixture("webhook_ping.json"), headers={"X-QuickR-Client": "ios; level=0; build=1"}
    )
    assert r.status_code == 200


def test_absent_from_openapi() -> None:
    from app.main import app

    assert not [p for p in app.openapi()["paths"] if "webhook" in p]


async def test_signature_counter_survives(db: AsyncSession, fake_asc: AscOn) -> None:
    await monitoring.signature_rejected("missing", "-", 0)
    await monitoring.signature_rejected("missing", "-", 0)
    assert (
        await db.scalar(select(AppSetting.value).where(AppSetting.key == monitoring.SIGNATURE_REJECTIONS))
        == "2"
    )
