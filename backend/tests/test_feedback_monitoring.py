"""Missed-delivery accounting, counters and the metrics file (docs/specs/feedback.md §6.3, §7, §8.2)."""

from __future__ import annotations

import json
import logging
import os
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import Settings, get_settings
from app.db import get_sessionmaker
from app.models import Feedback, FeedbackIngestState, FeedbackKind, FeedbackWebhookEvent
from app.services.feedback.sources.testflight import asc, monitoring
from app.services.feedback.sources.testflight.reconcile import Reconciler, RunResult
from tests.conftest import AscOn
from tests.fake_asc import FakeAsc, submission

CRASHES = "betaFeedbackCrashSubmissions"
SCREENSHOTS = "betaFeedbackScreenshotSubmissions"


def ago(**delta: float) -> str:
    return (datetime.now(UTC) - timedelta(**delta)).isoformat().replace("+00:00", "Z")


def crashes(*items: tuple[str, str]) -> list[dict[str, Any]]:
    return [submission("crash", asc_id, created) for asc_id, created in items]


async def set_settings(**values: str) -> None:
    async with get_sessionmaker()() as db:
        for key, value in values.items():
            await monitoring.set_setting(db, key, value)
        await db.commit()


async def webhook_active(since: str) -> None:
    await set_settings(**{monitoring.WEBHOOK_ACTIVE_SINCE: since})


async def after_backfill() -> None:
    """The backfill completed 4 hours ago and the webhook has delivered since 3 hours ago."""
    await set_settings(
        **{monitoring.BACKFILL_COMPLETED_AT: ago(hours=4), monitoring.WEBHOOK_ACTIVE_SINCE: ago(hours=3)}
    )


async def announce(asc_id: str, event_id: str) -> None:
    async with get_sessionmaker()() as db:
        db.add(
            FeedbackWebhookEvent(
                event_id=event_id,
                source="testflight",
                source_id=asc_id,
                event_type="betaFeedbackCrashSubmissionCreated",
            )
        )
        await db.commit()


async def run(reconciler: Reconciler) -> RunResult:
    result = await reconciler.run()
    assert result is not None
    return result


async def test_backfill_without_webhook_misses_nothing(db: AsyncSession, fake_asc: AscOn) -> None:
    fake_asc.fake.list_of(CRASHES, crashes(("A1", ago(hours=1)), ("A2", ago(hours=2)), ("A3", ago(days=2))))
    result = await run(Reconciler(fake_asc.client))
    assert (result.found, result.missed, result.streak) == (3, 0, 0)


async def test_ping_before_the_backfill_completes(db: AsyncSession, fake_asc: AscOn) -> None:
    await webhook_active(ago(hours=5))
    fake_asc.fake.list_of(CRASHES, crashes(("A1", ago(hours=1))))  # after the ping, unannounced
    result = await run(Reconciler(fake_asc.client))
    assert (result.found, result.missed) == (1, 0)


async def test_misses_and_the_streak(db: AsyncSession, fake_asc: AscOn, caplog: Any) -> None:
    caplog.set_level(logging.INFO, "app.services.feedback")
    fake = fake_asc.fake
    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)  # the backfill (empty)
    await after_backfill()
    fake.list_of(CRASHES, crashes(("M1", ago(minutes=30))))
    result = await run(reconciler)
    assert (result.found, result.missed, result.streak) == (1, 1, 1)
    assert await db.scalar(select(Feedback.missed_delivery).where(Feedback.source_id == "M1"))
    assert (
        "feedback.reconcile_found found=1 missed=1 missed_asc_ids=M1 webhook_expected=true "
        "backfill_done=true streak=1 full_sweep=false success=true"
    ) in caplog.text
    fake.list_of(CRASHES, crashes(("M2", ago(minutes=20)), ("M1", ago(minutes=30))))
    assert (await run(reconciler)).streak == 2
    assert await monitoring.get_setting(db, monitoring.MISSED_ITEMS) == "2"
    # A run that finds nothing new resets it.
    assert (await run(reconciler)).streak == 0


async def test_a_failed_run_resets_the_streak_and_the_next_counts_its_miss(
    db: AsyncSession, fake_asc: AscOn
) -> None:
    fake = fake_asc.fake
    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)
    await after_backfill()
    fake.list_of(CRASHES, crashes(("M1", ago(minutes=30))))
    assert (await run(reconciler)).streak == 1
    # This run stores M2 (a miss) from the screenshots, then fails on the crash list.
    fake.list_of(SCREENSHOTS, [submission("screenshot", "M2", ago(minutes=40))])
    fake.fail(CRASHES, 500)
    failed = await run(reconciler)
    assert (failed.success, failed.missed, failed.streak) == (False, 0, 0)
    assert await monitoring.get_setting(db, monitoring.MISSED_STREAK) == "0"
    counted = await run(reconciler)
    assert (counted.success, counted.missed, counted.missed_asc_ids, counted.streak) == (True, 1, ["M2"], 1)


async def test_an_announced_item_whose_ingest_failed_is_not_missed(db: AsyncSession, fake_asc: AscOn) -> None:
    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)
    await after_backfill()
    await announce("A1", "evt-a1")
    fake_asc.fake.list_of(CRASHES, crashes(("A1", ago(minutes=30))))
    result = await run(reconciler)
    assert (result.found, result.missed) == (1, 0)
    assert await db.scalar(select(Feedback.webhook_event_id).where(Feedback.source_id == "A1")) == "evt-a1"


async def test_inside_the_grace_is_deferred(db: AsyncSession, fake_asc: AscOn) -> None:
    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)
    await after_backfill()
    fake_asc.fake.list_of(CRASHES, crashes(("G1", ago(minutes=5))))
    result = await run(reconciler)
    assert (result.deferred, result.found, result.missed) == (1, 0, 0)
    assert await db.scalar(select(Feedback.id)) is None


async def test_older_than_the_webhook_is_not_missed(db: AsyncSession, fake_asc: AscOn) -> None:
    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)
    await after_backfill()
    await set_settings(**{monitoring.LAST_FULL_SWEEP_AT: ago(days=2)})  # due a full sweep
    fake_asc.fake.list_of(CRASHES, crashes(("O1", ago(days=3))))
    result = await run(reconciler)
    assert result.full_sweep
    assert (result.found, result.missed) == (1, 0)


async def test_counters_move_and_persist(db: AsyncSession, fake_asc: AscOn) -> None:
    await monitoring.fetch_failed(asc_id="A", kind="crash", stage="list", http_status=500, error="x")
    await monitoring.auth_failed(401)
    await monitoring.signature_rejected("mismatch", "-", 3)
    values = {k: await monitoring.get_setting(db, k) for k in monitoring.COUNTERS}
    assert values == {
        monitoring.MISSED_ITEMS: None,
        monitoring.FETCH_FAILURES: "1",
        monitoring.SIGNATURE_REJECTIONS: "1",
        monitoring.AUTH_FAILURES: "1",
    }


@pytest.fixture
def metrics_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    monkeypatch.setattr(get_settings(), "feedback_metrics_dir", str(tmp_path))
    return tmp_path


EXPECTED = """\
# HELP quickr_feedback_metrics_written_timestamp_seconds When this file was written.
# TYPE quickr_feedback_metrics_written_timestamp_seconds gauge
quickr_feedback_metrics_written_timestamp_seconds{{source="testflight"}} 1800000000
# HELP quickr_feedback_ingest_configured 1 when feedback ingest is configured.
# TYPE quickr_feedback_ingest_configured gauge
quickr_feedback_ingest_configured{{source="testflight"}} 1
# HELP quickr_feedback_webhook_expected 1 when the App Store Connect webhook is expected.
# TYPE quickr_feedback_webhook_expected gauge
quickr_feedback_webhook_expected{{source="testflight"}} 1
# HELP quickr_feedback_backfill_completed 1 once the first full sweep completed.
# TYPE quickr_feedback_backfill_completed gauge
quickr_feedback_backfill_completed{{source="testflight"}} 1
# HELP quickr_feedback_reconcile_last_run_timestamp_seconds When the last reconcile run ended (0: never).
# TYPE quickr_feedback_reconcile_last_run_timestamp_seconds gauge
quickr_feedback_reconcile_last_run_timestamp_seconds{{source="testflight"}} {ended}
# HELP quickr_feedback_reconcile_last_run_success 1 if the last reconcile run completed, else 0.
# TYPE quickr_feedback_reconcile_last_run_success gauge
quickr_feedback_reconcile_last_run_success{{source="testflight"}} 1
# HELP quickr_feedback_reconcile_last_run_found New feedback rows the last run stored.
# TYPE quickr_feedback_reconcile_last_run_found gauge
quickr_feedback_reconcile_last_run_found{{source="testflight"}} 1
# HELP quickr_feedback_reconcile_last_run_missed Missed deliveries the last run counted.
# TYPE quickr_feedback_reconcile_last_run_missed gauge
quickr_feedback_reconcile_last_run_missed{{source="testflight"}} 1
# HELP quickr_feedback_reconcile_missed_consecutive_runs Consecutive completed runs that each counted a miss.
# TYPE quickr_feedback_reconcile_missed_consecutive_runs gauge
quickr_feedback_reconcile_missed_consecutive_runs{{source="testflight"}} 1
# HELP quickr_feedback_missed_items_total Missed webhook deliveries ever counted.
# TYPE quickr_feedback_missed_items_total counter
quickr_feedback_missed_items_total{{source="testflight"}} 1
# HELP quickr_feedback_fetch_failures_total feedback.fetch_failed events ever.
# TYPE quickr_feedback_fetch_failures_total counter
quickr_feedback_fetch_failures_total{{source="testflight"}} 0
# HELP quickr_feedback_signature_rejections_total feedback.signature_rejected events ever.
# TYPE quickr_feedback_signature_rejections_total counter
quickr_feedback_signature_rejections_total{{source="testflight"}} 0
# HELP quickr_feedback_auth_failures_total feedback.auth_failed events ever.
# TYPE quickr_feedback_auth_failures_total counter
quickr_feedback_auth_failures_total{{source="testflight"}} 0
# HELP quickr_feedback_partial_items Feedback rows in the partial ingest state.
# TYPE quickr_feedback_partial_items gauge
quickr_feedback_partial_items{{source="testflight"}} 0
"""


async def test_metrics_file_after_a_run(db: AsyncSession, fake_asc: AscOn, metrics_dir: Path) -> None:
    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)
    await after_backfill()
    fake_asc.fake.list_of(CRASHES, crashes(("M1", ago(minutes=30))))
    await run(reconciler)
    target = metrics_dir / monitoring.METRICS_FILE
    assert target.exists()  # written by the run
    assert await monitoring.write_metrics(now=1_800_000_000)
    last_run = json.loads(await monitoring.get_setting(db, monitoring.LAST_RUN) or "{}")
    ended = datetime.fromisoformat(last_run["ended_at"]).timestamp()
    ended_text = str(int(ended)) if ended.is_integer() else f"{ended:.3f}"
    assert target.read_text() == EXPECTED.format(ended=ended_text)
    assert os.listdir(metrics_dir) == [monitoring.METRICS_FILE]  # no temp file left
    assert oct(target.stat().st_mode & 0o777) == "0o644"


async def test_metrics_heartbeat_and_counters_survive_a_restart(
    db: AsyncSession, fake_asc: AscOn, metrics_dir: Path
) -> None:
    await monitoring.fetch_failed(asc_id=None, kind=None, stage="list", http_status=500, error="x")
    await monitoring.write_metrics(now=100)
    first = (metrics_dir / monitoring.METRICS_FILE).read_text()
    assert 'quickr_feedback_metrics_written_timestamp_seconds{source="testflight"} 100\n' in first
    assert 'quickr_feedback_fetch_failures_total{source="testflight"} 1\n' in first
    await asc.reset()  # nothing in process memory matters: the values come from Postgres
    await monitoring.write_metrics(now=400)
    second = (metrics_dir / monitoring.METRICS_FILE).read_text()
    assert 'quickr_feedback_metrics_written_timestamp_seconds{source="testflight"} 400\n' in second
    assert 'quickr_feedback_fetch_failures_total{source="testflight"} 1\n' in second


async def test_no_metrics_dir_writes_nothing(db: AsyncSession, tmp_path: Path) -> None:
    assert get_settings().feedback_metrics_dir is None
    assert not await monitoring.write_metrics()


async def test_metrics_write_error_is_logged(
    db: AsyncSession, fake_asc: AscOn, monkeypatch: pytest.MonkeyPatch, tmp_path: Path, caplog: Any
) -> None:
    monkeypatch.setattr(get_settings(), "feedback_metrics_dir", str(tmp_path / "missing"))
    fake_asc.fake.list_of(CRASHES, crashes(("A1", ago(hours=1))))
    result = await run(Reconciler(fake_asc.client))
    assert result.success  # the run doesn't fail
    assert "feedback.metrics_write_failed" in caplog.text


async def test_not_configured_metric(db: AsyncSession) -> None:
    assert 'quickr_feedback_ingest_configured{source="testflight"} 0\n' in await monitoring.render(db, now=1)


# --- configuration (§7) -------------------------------------------------------------------


def test_unset_is_silent(caplog: Any) -> None:
    assert asc.load_config(Settings()) is None
    assert "feedback.config" not in caplog.text


def test_partial_configuration(caplog: Any) -> None:
    assert asc.load_config(Settings(asc_key_id="K", asc_app_id="1")) is None
    assert "feedback.config_incomplete missing=QUICKR_ASC_ISSUER_ID,QUICKR_ASC_KEY_P8" in caplog.text
    caplog.clear()
    assert asc.load_config(Settings(asc_webhook_secret="s")) is None
    assert "feedback.config_incomplete" in caplog.text


def test_bad_key(caplog: Any, tmp_path: Path) -> None:
    pem = "-----BEGIN PRIVATE KEY-----\nbm90IGEga2V5\n-----END PRIVATE KEY-----\n"
    common: dict[str, Any] = {"asc_key_id": "K", "asc_issuer_id": "I", "asc_app_id": "1"}
    assert asc.load_config(Settings(**common, asc_key_p8=pem)) is None
    assert "feedback.config_invalid" in caplog.text
    assert "bm90IGEga2V5" not in caplog.text
    assert asc.load_config(Settings(**common, asc_key_p8_file=str(tmp_path / "nope.p8"))) is None


def test_good_key_inline_and_file(tmp_path: Path) -> None:
    fake = FakeAsc.create()
    common: dict[str, Any] = {"asc_key_id": "K", "asc_issuer_id": "I", "asc_app_id": "1"}
    config = asc.load_config(Settings(**common, asc_key_p8=fake.pem.replace("\n", "\\n")))
    assert config is not None
    assert not config.webhook_enabled
    path = tmp_path / "asc.p8"
    path.write_text(fake.pem)
    config = asc.load_config(Settings(**common, asc_key_p8_file=str(path), asc_webhook_secret="s"))
    assert config is not None
    assert config.webhook_enabled


async def test_a_delivery_during_the_store_is_not_a_miss(
    db: AsyncSession, fake_asc: AscOn, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The webhook doesn't take the ingest lock: its event can commit after reconcile checked for
    one. The count at the end of the run sees it."""
    from app.services.feedback.sources.testflight import ingest as ingest_module

    reconciler = Reconciler(fake_asc.client)
    await run(reconciler)
    await after_backfill()
    checked = ingest_module._is_missed

    async def then_delivered(session: AsyncSession, asc_id: str, submitted_at: datetime) -> bool:
        missed = await checked(session, asc_id, submitted_at)
        await announce(asc_id, "late-event")
        return missed

    monkeypatch.setattr(ingest_module, "_is_missed", then_delivered)
    fake_asc.fake.list_of(CRASHES, crashes(("R1", ago(minutes=30))))
    result = await run(reconciler)
    assert (result.found, result.missed, result.streak) == (1, 0, 0)
    assert await db.scalar(select(Feedback.missed_delivery).where(Feedback.source_id == "R1")) is False


async def test_partial_metric_counts_only_testflight(db: AsyncSession) -> None:
    db.add(
        Feedback(
            source="other",
            source_id="X",
            kind=FeedbackKind.crash,
            submitted_at=datetime(2026, 1, 1, tzinfo=UTC),
            source_data={},
            ingest_state=FeedbackIngestState.partial,
        )
    )
    await db.commit()
    assert 'quickr_feedback_partial_items{source="testflight"} 0\n' in await monitoring.render(db, now=1)
