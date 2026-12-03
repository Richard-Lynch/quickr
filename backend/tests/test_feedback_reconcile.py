"""The reconcile job (docs/specs/feedback.md §6.1, §6.2)."""

from __future__ import annotations

import asyncio
from datetime import UTC, datetime, timedelta
from types import SimpleNamespace
from typing import Any

import pytest
from sqlalchemy import select, text, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_engine
from app.models import Feedback, FeedbackIngestState
from app.services.feed import FEED_LOCK_ID
from app.services.feedback.sources.testflight import asc, monitoring, reconcile
from app.services.feedback.sources.testflight.reconcile import RECONCILE_LOCK_ID, Reconciler
from tests.conftest import AscOn
from tests.fake_asc import fixture, submission

CRASHES = "betaFeedbackCrashSubmissions"
SCREENSHOTS = "betaFeedbackScreenshotSubmissions"


def ago(**delta: float) -> str:
    return (datetime.now(UTC) - timedelta(**delta)).isoformat().replace("+00:00", "Z")


def crashes(*items: tuple[str, str]) -> list[dict[str, Any]]:
    return [submission("crash", asc_id, created) for asc_id, created in items]


async def stored(db: AsyncSession) -> set[str]:
    return set((await db.scalars(select(Feedback.source_id))).all())


async def test_empty_table_backfills_every_page(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.list_of(
        CRASHES, crashes(("A1", ago(hours=1)), ("A2", ago(days=10)), ("A3", ago(days=400))), page_size=1
    )
    fake.list_of(SCREENSHOTS, [submission("screenshot", "S1", ago(days=3))])
    result = await Reconciler(fake_asc.client).run()
    assert result is not None
    assert (result.success, result.full_sweep, result.ingested, result.pages) == (True, True, 4, 4)
    assert await stored(db) == {"A1", "A2", "A3", "S1"}
    assert await monitoring.get_setting(db, monitoring.BACKFILL_COMPLETED_AT) is not None
    assert await monitoring.get_setting(db, monitoring.LAST_FULL_SWEEP_AT) is not None


async def test_incremental_stop_and_daily_sweep(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.list_of(CRASHES, crashes(("K1", ago(hours=1)), ("K2", ago(hours=72))), page_size=1)
    reconciler = Reconciler(fake_asc.client)
    await reconciler.run()  # the startup sweep stores both
    # Behind the known old K2, an item that was missed (say, a failed fetch before it was stored).
    fake.list_of(
        CRASHES,
        crashes(("N1", ago(hours=2)), ("K1", ago(hours=1)), ("K2", ago(hours=72)), ("M1", ago(hours=80))),
        page_size=1,
    )
    result = await reconciler.run()
    assert result is not None
    assert not result.full_sweep
    # Not stopped by K1 (inside the 48 h window); stopped after K2's page: M1 isn't seen.
    assert await stored(db) == {"K1", "K2", "N1"}
    assert result.pages == 3 + 1  # three crash pages, one (empty) screenshot page
    # A day later the full sweep finds it.
    await db.execute(
        text("UPDATE app_settings SET value = :v WHERE key = :k"),
        {"v": ago(hours=25), "k": monitoring.LAST_FULL_SWEEP_AT},
    )
    await db.commit()
    result = await reconciler.run()
    assert result is not None
    assert result.full_sweep
    assert "M1" in await stored(db)


async def test_an_unfinished_sweep_is_not_recorded(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.list_of(CRASHES, crashes(("A1", ago(hours=1)), ("A2", ago(days=10))), page_size=1)
    fake.fail("cursor=1", 429, fixture("error_429.json"))
    result = await Reconciler(fake_asc.client).run()
    assert result is not None
    assert not result.success
    assert await monitoring.get_setting(db, monitoring.LAST_FULL_SWEEP_AT) is None
    assert await monitoring.get_setting(db, monitoring.BACKFILL_COMPLETED_AT) is None


async def test_429_stops_the_run(db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    fake = fake_asc.fake
    fake.list_of(CRASHES, crashes(("A1", ago(hours=1))))
    fake.fail(SCREENSHOTS, 429, fixture("error_429.json"))
    result = await Reconciler(fake_asc.client).run()
    assert result is not None
    assert not result.success
    assert fake.api_requests(CRASHES) == []  # both kinds stop
    assert "feedback.rate_limited" in caplog.text


async def test_auth_failure_stops_and_counts(db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.fail(SCREENSHOTS, 401, times=2)
    result = await Reconciler(fake_asc.client).run()
    assert result is not None
    assert not result.success
    assert await monitoring.get_setting(db, monitoring.AUTH_FAILURES) == "1"


async def test_bad_next_link_ends_the_listing(db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    page = fixture("list_crash.json")
    page["links"]["next"] = "https://evil.example.net/v1/next"
    fake_asc.fake.fail(lambda r: CRASHES in r.url.path, 200, page)
    result = await Reconciler(fake_asc.client).run()
    assert result is not None
    assert result.ingested == 1
    assert not result.success  # the listing was cut short
    assert not [r for r in fake_asc.fake.requests if r.url.host == "evil.example.net"]
    assert "error=bad_next_link" in caplog.text
    assert await monitoring.get_setting(db, monitoring.LAST_FULL_SWEEP_AT) is None


async def test_retries_partials_once_per_run(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    old = crashes(("P1", ago(days=5)))
    fake.list_of(CRASHES, old)
    fake.crash_logs["P1"] = "log"
    fake.fail("crashLog", 500, times=None)
    reconciler = Reconciler(fake_asc.client)
    await reconciler.run()
    assert (await db.scalar(select(Feedback.ingest_attempts).where(Feedback.source_id == "P1"))) == 1
    fake.list_of(CRASHES, [])  # no longer listed: retried from the table, by id
    result = await reconciler.run()
    assert result is not None
    assert result.retried == 1
    db.expire_all()
    assert (await db.scalar(select(Feedback.ingest_attempts).where(Feedback.source_id == "P1"))) == 2
    fake.rules.clear()
    await reconciler.run()
    db.expire_all()
    assert await db.scalar(select(Feedback.ingest_state).where(Feedback.source_id == "P1")) == (
        FeedbackIngestState.complete
    )


async def test_a_listed_partial_is_retried_once(db: AsyncSession, fake_asc: AscOn) -> None:
    fake = fake_asc.fake
    fake.list_of(CRASHES, crashes(("P2", ago(hours=1))))
    fake.fail("crashLog", 500, times=None)
    reconciler = Reconciler(fake_asc.client)
    await reconciler.run()
    await reconciler.run()  # listed as partial, retried in the listing, not again from the table
    assert (await db.scalar(select(Feedback.ingest_attempts).where(Feedback.source_id == "P2"))) == 2


async def test_held_lock_skips_the_run(fake_asc: AscOn) -> None:
    async with get_engine().connect() as conn:
        await conn.execute(text("SELECT pg_advisory_lock(:id)"), {"id": RECONCILE_LOCK_ID})
        try:
            assert await Reconciler(fake_asc.client).run() is None
        finally:
            await conn.execute(text("SELECT pg_advisory_unlock(:id)"), {"id": RECONCILE_LOCK_ID})
            await conn.commit()
    assert fake_asc.fake.requests == []


async def test_never_takes_the_feed_lock(db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.list_of(CRASHES, crashes(("A1", ago(hours=1))))
    async with get_engine().connect() as conn:
        await conn.execute(text("SELECT pg_advisory_lock(:id)"), {"id": FEED_LOCK_ID})
        try:
            result = await asyncio.wait_for(Reconciler(fake_asc.client).run(), 10)
        finally:
            await conn.execute(text("SELECT pg_advisory_unlock(:id)"), {"id": FEED_LOCK_ID})
            await conn.commit()
    assert result is not None
    assert result.success


async def test_partial_rows_at_the_limit_are_not_retried(db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.list_of(CRASHES, crashes(("P3", ago(days=5))))
    fake_asc.fake.fail("crashLog", 500)
    reconciler = Reconciler(fake_asc.client)
    await reconciler.run()
    await db.execute(update(Feedback).values(ingest_attempts=10))
    await db.commit()
    fake_asc.fake.list_of(CRASHES, [])
    result = await reconciler.run()
    assert result is not None
    assert result.retried == 0


async def test_lifespan_starts_only_when_configured(monkeypatch: pytest.MonkeyPatch, fake_asc: AscOn) -> None:
    settings = SimpleNamespace(scheduler_enabled=True, feedback_reconcile_interval_seconds=600.0)
    monkeypatch.setattr(reconcile, "get_settings", lambda: settings)
    monkeypatch.setattr(asc, "reset", _noop)
    async with reconcile.lifespan(None):
        assert reconcile._Loop.wake is not None or await _started()
    monkeypatch.setattr(asc, "get_client", lambda: None)
    async with reconcile.lifespan(None):
        await asyncio.sleep(0)
        assert reconcile._Loop.wake is None


async def _noop() -> None:
    return None


async def _started() -> bool:
    await asyncio.sleep(0.01)
    return reconcile._Loop.wake is not None


async def test_another_sources_row_is_not_known(db: AsyncSession, fake_asc: AscOn) -> None:
    from app.models import FeedbackKind

    db.add(
        Feedback(
            source="other",
            source_id="A1",
            kind=FeedbackKind.crash,
            submitted_at=datetime(2026, 1, 1, tzinfo=UTC),
            source_data={},
            ingest_state=FeedbackIngestState.partial,
        )
    )
    await db.commit()
    fake_asc.fake.list_of(CRASHES, crashes(("A1", ago(hours=1))))
    result = await Reconciler(fake_asc.client).run()
    assert result is not None
    assert (result.ingested, result.retried) == (1, 0)  # stored for testflight; the other row untouched
