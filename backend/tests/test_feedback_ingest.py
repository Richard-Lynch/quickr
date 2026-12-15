"""The ingest pipeline and the ASC client (docs/specs/feedback.md §3, §4), against the fake ASC."""

from __future__ import annotations

import asyncio
import hashlib
import itertools
import logging
from datetime import UTC, datetime, timedelta
from typing import Any

import httpx
import jwt
import pytest
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import undefer

from app.db import get_sessionmaker
from app.models import (
    Feedback,
    FeedbackCrashLog,
    FeedbackIngestState,
    FeedbackKind,
    FeedbackScreenshot,
    FeedbackStatus,
)
from app.services.feedback.common import cap_source_data, sniff
from app.services.feedback.sources.testflight import asc
from app.services.feedback.sources.testflight.asc import (
    AscAuthError,
    AscClient,
    AscForbidden,
    AscIncludeRejected,
    AscRateLimited,
    allowed_image_url,
    allowed_next_link,
    parse_remaining,
)
from app.services.feedback.sources.testflight.ingest import MAX_CRASH_LOG_CHARS, ingest
from tests.conftest import AscOn
from tests.fake_asc import CDN, HEIC, HTML, FakeAsc, fixture, jpeg_bytes, png_bytes, submission

SID = "AD8JvKbr0BK0Cj9OnM6WO6I"
CID = "AJkNqaay7hv3BBsG5EzEV_g"
BUILD = "805114c2-ebdb-4656-9069-2ba424ae0a94"


async def run(on: AscOn, kind: str, asc_id: str, **kw: Any) -> Any:
    return await ingest(get_sessionmaker(), on.client, kind, asc_id, **kw)  # type: ignore[arg-type]


async def row(db: AsyncSession, asc_id: str) -> Feedback:
    db.expire_all()
    result = await db.scalar(select(Feedback).where(Feedback.source_id == asc_id))
    assert result is not None
    return result


async def shots(db: AsyncSession, feedback_id: Any) -> list[FeedbackScreenshot]:
    stmt = (
        select(FeedbackScreenshot)
        .options(undefer(FeedbackScreenshot.data))
        .where(FeedbackScreenshot.feedback_id == feedback_id)
        .order_by(FeedbackScreenshot.position)
    )
    return list((await db.scalars(stmt)).all())


def serve_fixture_screenshot(fake: FakeAsc) -> dict[str, Any]:
    doc = fixture("screenshot_submission.json")
    urls = [s["url"].split("?")[0] for s in doc["data"]["attributes"]["screenshots"]]
    fake.submissions[SID] = doc
    fake.images[urls[0]] = png_bytes()
    fake.images[urls[1]] = jpeg_bytes()
    return doc


# --- mapping ---------------------------------------------------------------------------------


async def test_screenshot_mapping(db: AsyncSession, fake_asc: AscOn) -> None:
    serve_fixture_screenshot(fake_asc.fake)
    outcome = await run(fake_asc, "screenshot", SID, event_id="evt-1")
    assert (outcome.result, outcome.state) == ("stored", FeedbackIngestState.complete)
    r = await row(db, SID)
    assert r.kind == FeedbackKind.screenshot
    assert r.status == FeedbackStatus.new
    assert r.comment == "  The timer skips a lap  \nwhen the screen locks.\n\nSteps: start, lock, wait."
    assert (r.reporter_email, r.reporter_first_name, r.reporter_last_name) == (
        "tester@example.com",
        "Test",
        "Tester",
    )
    assert (r.build_number, r.app_version, r.build_bundle_id, r.source_data["asc_build_id"]) == (
        "20261021.194105",
        "0.4.5",
        "com.bahumia.quickr",
        BUILD,
    )
    assert (r.device_model, r.device_family, r.device_platform, r.app_platform) == (
        "iPhone17_2",
        "IPHONE",
        "IOS",
        "IOS",
    )
    assert (r.os_version, r.architecture, r.locale, r.time_zone) == (
        "27.2.1",
        "arm64e",
        "en-GB",
        "Europe/London",
    )
    assert (r.connection_type, r.paired_apple_watch) == ("WIFI", "Apple Watch Series 11")
    assert (r.battery_percent, r.screen_width_pt, r.screen_height_pt) == (30, 440, 956)
    assert (r.app_uptime_ms, r.disk_bytes_available, r.disk_bytes_total) == (
        5123456,
        69222400000,
        511414849536,
    )
    assert r.submitted_at.isoformat() == "2026-12-02T09:15:30.250000+00:00"
    assert (r.webhook_event_id, r.ingest_attempts, r.missed_delivery) == ("evt-1", 1, False)
    assert r.note is None
    assert r.issue_url is None
    # source_data: the build id, the resource and its build and tester, the URLs' signatures gone.
    raw_urls = [s["url"] for s in r.source_data["resource"]["attributes"]["screenshots"]]
    assert raw_urls == [
        "https://tf-feedback.itunes.apple.com/eimg/Syn/the/tic/one/original.png",
        "https://tf-feedback.itunes.apple.com/eimg/Syn/the/tic/two/original.jpg",
    ]
    assert [i["type"] for i in r.source_data["included"]] == ["builds", "betaTesters"]
    images = await shots(db, r.id)
    assert [(s.position, s.width, s.height, s.content_type, s.error) for s in images] == [
        (0, 1320, 2868, "image/png", None),
        (1, 1320, 2868, "image/jpeg", None),
    ]
    assert images[0].data == png_bytes()
    assert images[0].byte_size == len(png_bytes())
    assert images[0].sha256 == hashlib.sha256(png_bytes()).hexdigest()


async def test_crash_mapping_and_log(db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.add(fixture("crash_submission.json"))
    fake_asc.fake.crash_logs[CID] = "Exception Type: EXC_CRASH\n"
    assert (await run(fake_asc, "crash", CID)).state == FeedbackIngestState.complete
    r = await row(db, CID)
    assert r.kind == FeedbackKind.crash
    assert r.comment == "Crashed while in the background "
    log = await db.get(FeedbackCrashLog, r.id)
    assert log is not None
    assert (log.log_text, log.truncated) == ("Exception Type: EXC_CRASH\n", False)
    assert await shots(db, r.id) == []


async def test_real_list_shape_without_build(db: AsyncSession, fake_asc: AscOn) -> None:
    """The observed list item: build.data null, null attributes, the tester's extra attributes."""
    page = fixture("list_screenshots.page1.json")
    item = page["data"][0]
    # Keep the captured URL valid for this mapping test. Expiry is tested separately.
    shot = item["attributes"]["screenshots"][0]
    shot["expirationDate"] = (datetime.now(UTC) + timedelta(days=1)).isoformat()
    fake_asc.fake.images[shot["url"].split("?")[0]] = jpeg_bytes()
    outcome = await run(
        fake_asc, "screenshot", item["id"], resource={"data": item, "included": page["included"]}
    )
    assert outcome.state == FeedbackIngestState.complete
    r = await row(db, item["id"])
    assert (r.build_number, r.app_version, r.source_data["asc_build_id"]) == (None, None, None)
    assert (r.app_uptime_ms, r.paired_apple_watch) == (None, None)
    assert (r.reporter_first_name, r.device_model) == ("Test", "iPhone17_2")
    assert fake_asc.fake.api_requests("preReleaseVersion") == []  # no build, no lookup
    assert "?" not in r.source_data["resource"]["attributes"]["screenshots"][0]["url"]


async def test_missing_tester_and_wrong_types(db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    doc = submission("screenshot", "ANoTester", "2026-12-01T00:00:00Z", tester=False)
    doc["data"]["attributes"]["batteryPercentage"] = "thirty"
    doc["data"]["attributes"]["deviceModel"] = 17
    fake_asc.fake.add(doc)
    assert (await run(fake_asc, "screenshot", "ANoTester")).state == FeedbackIngestState.complete
    r = await row(db, "ANoTester")
    assert (r.reporter_first_name, r.battery_percent, r.device_model) == (None, None, None)
    assert r.source_data["resource"]["attributes"]["batteryPercentage"] == "thirty"  # source_data keeps it
    assert "feedback.unexpected_field field=batteryPercentage" in caplog.text
    assert "thirty" not in caplog.text


async def test_unparsable_date_stores_nothing(db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    doc = submission("crash", "ABadDate", "yesterday")
    fake_asc.fake.add(doc)
    assert (await run(fake_asc, "crash", "ABadDate")).result == "unmappable"
    assert await db.scalar(select(Feedback.id)) is None
    assert "feedback.fetch_failed asc_id=ABadDate kind=crash stage=map" in caplog.text


# --- images -------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("data", "expected"),
    [
        (png_bytes(), "image/png"),
        (jpeg_bytes(), "image/jpeg"),
        (HEIC, "image/heic"),
        (b"RIFF\x00\x00\x00\x00WEBPVP8 ", "image/webp"),
        (HTML, None),
        (b"GIF89a", None),
        (b"", None),
    ],
)
def test_sniff(data: bytes, expected: str | None) -> None:
    assert sniff(data) == expected


@pytest.mark.parametrize(
    ("url", "ok"),
    [
        ("https://tf-feedback.itunes.apple.com/a.jpg?x=1", True),
        ("https://apple.com/a.jpg", True),
        ("https://TF-Feedback.Apple.COM:443/a.jpg", True),
        ("http://tf-feedback.itunes.apple.com/a.jpg", False),
        ("https://tf-feedback.itunes.apple.com:8443/a.jpg", False),
        ("https://user:pw@tf-feedback.itunes.apple.com/a.jpg", False),
        ("https://evil-apple.com/a.jpg", False),
        ("https://apple.com.evil.net/a.jpg", False),
        ("not a url", False),
    ],
)
def test_image_destination_check(url: str, ok: bool) -> None:
    assert allowed_image_url(url) is ok


def test_next_link_check() -> None:
    assert allowed_next_link("https://api.appstoreconnect.apple.com/v1/apps/1/x?cursor=2")
    assert not allowed_next_link("https://api.appstoreconnect.apple.com.evil.net/v1")
    assert not allowed_next_link("http://api.appstoreconnect.apple.com/v1")
    assert not allowed_next_link("https://api.appstoreconnect.apple.com:444/v1")


@pytest.mark.parametrize(
    "url",
    [
        "http://tf-feedback.itunes.apple.com/x.png",
        "https://tf-feedback.itunes.apple.com:8443/x.png",
        "https://u:p@tf-feedback.itunes.apple.com/x.png",
        "https://evil-apple.com/x.png",
        "https://apple.com.evil.net/x.png",
    ],
)
async def test_blocked_destinations_are_never_requested(
    db: AsyncSession, fake_asc: AscOn, caplog: Any, url: str
) -> None:
    fake_asc.fake.add(submission("screenshot", "ABlocked", "2026-12-01T00:00:00Z", images=[url]))
    outcome = await run(fake_asc, "screenshot", "ABlocked")
    assert outcome.state == FeedbackIngestState.partial
    assert fake_asc.fake.cdn_requests() == []
    (s,) = await shots(db, (await row(db, "ABlocked")).id)
    assert (s.error, s.data) == ("download_failed", None)
    assert "error=blocked_destination" in caplog.text
    assert "host=" in caplog.text


async def test_redirects(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    a, b = f"{CDN}/a.png", "https://other.apple.com/b.png"
    fake.add(submission("screenshot", "AHop", "2026-12-01T00:00:00Z", images=[a]))
    fake.images.pop(a)
    fake.redirects[a] = b
    fake.images[b] = png_bytes()
    assert (await run(fake_asc, "screenshot", "AHop")).state == FeedbackIngestState.complete

    fake.add(submission("screenshot", "AEvil", "2026-12-01T00:00:00Z", images=[f"{CDN}/c.png"]))
    fake.images.pop(f"{CDN}/c.png")
    fake.redirects[f"{CDN}/c.png"] = "https://evil.example.net/c.png"
    assert (await run(fake_asc, "screenshot", "AEvil")).state == FeedbackIngestState.partial
    assert not [r for r in fake.requests if r.url.host == "evil.example.net"]

    chain = [f"{CDN}/r{i}.png" for i in range(5)]
    fake.add(submission("screenshot", "ALoop", "2026-12-01T00:00:00Z", images=[chain[0]]))
    fake.images.pop(chain[0])
    for here, there in itertools.pairwise(chain):
        fake.redirects[here] = there
    fake.images[chain[-1]] = png_bytes()
    assert (await run(fake_asc, "screenshot", "ALoop")).state == FeedbackIngestState.partial  # > 3 hops


async def test_too_large_and_unsupported_are_final(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    big, html = f"{CDN}/big.png", f"{CDN}/page.png"
    fake.add(submission("screenshot", "AFinal", "2026-12-01T00:00:00Z", images=[big, html]))
    fake.images[big] = b"\x89PNG\r\n\x1a\n" + b"\0" * asc.MAX_SCREENSHOT_BYTES
    fake.images[html] = HTML
    assert (await run(fake_asc, "screenshot", "AFinal")).state == FeedbackIngestState.complete
    images = await shots(db, (await row(db, "AFinal")).id)
    assert [(s.error, s.data) for s in images] == [("too_large", None), ("unsupported_type", None)]


async def test_expired_url_refetches_once(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    old, new = f"{CDN}/old.png", f"{CDN}/new.png"
    listed = submission("screenshot", "AExp", "2026-12-01T00:00:00Z", images=[old])
    fake.add(submission("screenshot", "AExp", "2026-12-01T00:00:00Z", images=[new]))
    fake.fail(lambda r: r.url.path == "/old.png", 403)
    outcome = await run(fake_asc, "screenshot", "AExp", resource=listed)
    assert outcome.state == FeedbackIngestState.complete
    assert len(fake.api_requests("/betaFeedbackScreenshotSubmissions/AExp")) == 1

    past = submission("screenshot", "APast", "2026-12-01T00:00:00Z", images=[f"{CDN}/stale.png"])
    past["data"]["attributes"]["screenshots"][0]["expirationDate"] = "2020-01-01T00:00:00Z"
    fake.add(submission("screenshot", "APast", "2026-12-01T00:00:00Z", images=[f"{CDN}/fresh.png"]))
    assert (await run(fake_asc, "screenshot", "APast", resource=past)).state == FeedbackIngestState.complete
    assert not [r for r in fake.requests if r.url.path == "/stale.png"]


async def test_stored_bytes_are_never_replaced(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    a, b = f"{CDN}/keep.png", f"{CDN}/flaky.png"
    fake.add(submission("screenshot", "AKeep", "2026-12-01T00:00:00Z", images=[a, b]))
    fake.fail(lambda r: r.url.path == "/flaky.png", 500)
    assert (await run(fake_asc, "screenshot", "AKeep")).state == FeedbackIngestState.partial
    r = await row(db, "AKeep")
    assert (r.ingest_error, r.ingest_attempts) == ("screenshot 1", 1)
    fake.images[a] = jpeg_bytes()  # what Apple serves now must not replace the stored PNG
    outcome = await run(fake_asc, "screenshot", "AKeep")
    assert (outcome.result, outcome.state) == ("retried", FeedbackIngestState.complete)
    images = await shots(db, r.id)
    assert [s.content_type for s in images] == ["image/png", "image/png"]
    assert [r.url.path for r in fake.cdn_requests()].count("/keep.png") == 1
    assert (await row(db, "AKeep")).ingest_attempts == 2


# --- crash logs, versions, failures ----------------------------------------------------------


async def test_crash_log_404_is_complete_without_log(db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.add(fixture("crash_submission.json"))
    assert (await run(fake_asc, "crash", CID)).state == FeedbackIngestState.complete
    assert await db.get(FeedbackCrashLog, (await row(db, CID)).id) is None


async def test_crash_log_500_partial_then_retried(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.add(fixture("crash_submission.json"))
    fake.crash_logs[CID] = "x" * (MAX_CRASH_LOG_CHARS + 5)
    fake.fail("crashLog", 500)
    assert (await run(fake_asc, "crash", CID)).state == FeedbackIngestState.partial
    assert (await row(db, CID)).ingest_error == "crash_log"
    assert (await run(fake_asc, "crash", CID)).state == FeedbackIngestState.complete
    log = await db.get(FeedbackCrashLog, (await row(db, CID)).id)
    assert log is not None
    assert log.truncated
    assert len(log.log_text) == MAX_CRASH_LOG_CHARS


async def test_app_version_failure_is_partial(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    serve_fixture_screenshot(fake)
    fake.fail("preReleaseVersion", 503)
    assert (await run(fake_asc, "screenshot", SID)).state == FeedbackIngestState.partial
    assert (await row(db, SID)).ingest_error == "app_version"
    assert (await run(fake_asc, "screenshot", SID)).state == FeedbackIngestState.complete
    assert (await row(db, SID)).app_version == "0.4.5"
    # Cached per build: one more ingest of the same build makes no lookup.
    before = len(fake.api_requests("preReleaseVersion"))
    fake.add(submission("crash", "ASameBuild", "2026-12-01T00:00:00Z"))
    await run(fake_asc, "crash", "ASameBuild")
    assert len(fake.api_requests("preReleaseVersion")) == before


async def test_ten_failures_make_it_failed(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.add(fixture("crash_submission.json"))
    fake.fail("crashLog", 500, times=None)
    for attempt in range(1, 11):
        outcome = await run(fake_asc, "crash", CID)
        expected = FeedbackIngestState.failed if attempt == 10 else FeedbackIngestState.partial
        assert outcome.state == expected
    assert (await row(db, CID)).ingest_attempts == 10
    assert (await run(fake_asc, "crash", CID)).result == "duplicate"


async def test_gone(db: AsyncSession, fake_asc: AscOn) -> None:
    assert (await run(fake_asc, "crash", "ANope")).result == "gone"
    assert await db.scalar(select(Feedback.id)) is None
    fake = fake_asc.fake
    fake.add(fixture("crash_submission.json"))
    fake.fail("crashLog", 500)
    await run(fake_asc, "crash", CID)
    fake.submissions.clear()
    outcome = await run(fake_asc, "crash", CID)
    assert (outcome.result, outcome.state) == ("gone", FeedbackIngestState.failed)
    assert (await row(db, CID)).ingest_state == FeedbackIngestState.failed


async def test_include_rejected_sets_the_flag(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.add(fixture("crash_submission.json"))
    fake.reject_include_by_id = True
    with pytest.raises(AscIncludeRejected):
        await run(fake_asc, "crash", CID)
    assert fake_asc.client.by_id_include_supported is False
    # A partial row's retry then fetches without include.
    fake.fail("crashLog", 500)
    listed = fixture("list_crash.json")
    await run(fake_asc, "crash", CID, resource={"data": listed["data"][0], "included": listed["included"]})
    assert (await run(fake_asc, "crash", CID)).state == FeedbackIngestState.complete
    assert "include" not in fake.api_requests(f"/betaFeedbackCrashSubmissions/{CID}")[-1].url.params
    # The retry's answer had no build or tester: the stored ones (and source_data's) are kept.
    r = await row(db, CID)
    assert (r.reporter_first_name, r.reporter_last_name, r.build_number) == (
        "Test",
        "Tester",
        "20261021.194105",
    )
    assert [i["type"] for i in r.source_data["included"]] == ["builds", "betaTesters"]


async def test_concurrent_ingest_stores_one_row(db: AsyncSession, fake_asc: AscOn) -> None:
    serve_fixture_screenshot(fake_asc.fake)
    outcomes = await asyncio.gather(*(run(fake_asc, "screenshot", SID) for _ in range(3)))
    assert sorted(o.result for o in outcomes) == ["duplicate", "duplicate", "stored"]
    assert len((await db.scalars(select(Feedback.id))).all()) == 1


async def test_ingest_never_touches_triage(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.add(fixture("crash_submission.json"))
    fake.fail("crashLog", 500)
    await run(fake_asc, "crash", CID)
    await db.execute(
        update(Feedback)
        .where(Feedback.source_id == CID)
        .values(status=FeedbackStatus.triaged, note="mine", issue_url="https://example.com/1")
    )
    await db.commit()
    await run(fake_asc, "crash", CID)
    r = await row(db, CID)
    assert (r.ingest_state, r.status, r.note, r.issue_url) == (
        FeedbackIngestState.complete,
        FeedbackStatus.triaged,
        "mine",
        "https://example.com/1",
    )


# --- the client -------------------------------------------------------------------------------


def test_parse_remaining() -> None:
    assert parse_remaining("user-hour-lim:3600;user-hour-rem:3412") == 3412
    assert parse_remaining(None) is None
    assert parse_remaining("garbage") is None
    assert parse_remaining("user-hour-rem:lots") is None


async def test_jwt_and_auth_errors(fake_asc: AscOn) -> None:
    fake, client = fake_asc.fake, fake_asc.client
    fake.add(fixture("crash_submission.json"))
    fake.fail(CID, 401)  # once: re-signed and retried
    await client.submission("crash", CID)
    tokens = [r.headers["authorization"] for r in fake.api_requests()]
    assert len(tokens) == 2
    claims = jwt.decode(
        tokens[1][7:], fake.key.public_key(), algorithms=["ES256"], audience="appstoreconnect-v1"
    )
    assert claims["exp"] - claims["iat"] == 1140
    fake.fail(CID, 401, times=2)
    with pytest.raises(AscAuthError):
        await client.submission("crash", CID)
    fake.fail(CID, 403)
    with pytest.raises(AscForbidden):
        await client.submission("crash", CID)
    fake.fail(CID, 429, fixture("error_429.json"))
    with pytest.raises(AscRateLimited):
        await client.submission("crash", CID)


def test_token_is_cached_and_resigned_after_15_minutes() -> None:
    fake = FakeAsc.create()
    now = [1_800_000_000.0]
    token = asc.AscToken(fake.config(), clock=lambda: now[0])
    first = token.get()
    now[0] += 899
    assert token.get() == first
    now[0] += 1
    assert token.get() != first


async def test_cdn_gets_no_authorization(fake_asc: AscOn) -> None:
    transport = httpx.MockTransport(fake_asc.fake.handle)
    client = AscClient(fake_asc.fake.config(), transport=transport, cdn_transport=transport)
    fake_asc.fake.images[f"{CDN}/x.png"] = png_bytes()
    result = await client.download(f"{CDN}/x.png?sig=test")
    assert result.data == png_bytes()
    assert all("authorization" not in r.headers for r in fake_asc.fake.cdn_requests())
    await client.aclose()


async def test_signed_urls_never_reach_the_logs(db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    caplog.set_level(logging.DEBUG)
    url = f"{CDN}/signed.png?Expires=1&Signature=SECRETSIG&p_sig=OTHER"
    fake_asc.fake.add(submission("screenshot", "ASigned", "2026-12-01T00:00:00Z", images=[url]))
    fake_asc.fake.fail(lambda r: r.url.path == "/signed.png", 500)
    await run(fake_asc, "screenshot", "ASigned")
    assert "signed.png" in caplog.text  # httpx logged the request...
    assert "SECRETSIG" not in caplog.text  # ...without its signature
    assert "OTHER" not in caplog.text


async def test_source_columns_and_oversized_source_data(
    db: AsyncSession, fake_asc: AscOn, caplog: Any
) -> None:
    doc = submission("crash", "ABig", "2026-12-01T00:00:00Z", comment="x" * 70_000)
    fake_asc.fake.add(doc)
    await run(fake_asc, "crash", "ABig")
    r = await row(db, "ABig")
    assert (r.source, r.source_id) == ("testflight", "ABig")
    assert r.comment == "x" * 70_000  # the column keeps it all
    assert r.source_data["truncated"] is True
    assert r.source_data["asc_build_id"] == BUILD  # scalar keys are kept
    assert r.source_data["included"] is None
    assert r.source_data["resource"] is None
    assert "feedback.source_data_truncated source=testflight source_id=ABig" in caplog.text


def test_cap_keeps_small_documents() -> None:
    doc: dict[str, Any] = {"asc_build_id": None, "resource": {"id": "A"}, "included": []}
    assert cap_source_data("testflight", "A", doc, ("included", "resource")) is doc


def test_cap_when_scalars_alone_are_too_big() -> None:
    doc: dict[str, Any] = {"asc_build_id": "x" * 70_000, "resource": {}, "included": []}
    assert cap_source_data("testflight", "A", doc, ("included", "resource")) == {"truncated": True}


async def test_same_id_in_another_source_is_independent(db: AsyncSession, fake_asc: AscOn) -> None:
    other = Feedback(
        source="other",
        source_id=CID,
        kind=FeedbackKind.crash,
        submitted_at=datetime(2026, 1, 1, tzinfo=UTC),
        source_data={},
        ingest_state=FeedbackIngestState.partial,
    )
    db.add(other)
    await db.commit()
    fake_asc.fake.add(fixture("crash_submission.json"))
    outcome = await run(fake_asc, "crash", CID)
    assert outcome.result == "stored"  # not the other source's row
    rows = (await db.execute(select(Feedback.source, Feedback.source_id).order_by(Feedback.source))).all()
    assert [tuple(r) for r in rows] == [("other", CID), ("testflight", CID)]
