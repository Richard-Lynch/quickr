"""Feedback (TestFlight its first source): ``feedback``, ``feedback_screenshots``, ``feedback_crash_logs`` and
``feedback_webhook_events`` (docs/specs/feedback.md §2)

Revision ID: a8b5c1d6e437
Revises: f7a4b0c5d326
Create Date: 2026-12-03 12:00:00.000000

"""

from collections.abc import Sequence

import sqlalchemy as sa
from sqlalchemy.dialects import postgresql

from alembic import op

# revision identifiers, used by Alembic.
revision: str = "a8b5c1d6e437"
down_revision: str | Sequence[str] | None = "f7a4b0c5d326"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

KIND = postgresql.ENUM("screenshot", "crash", name="feedback_kind")
STATUS = postgresql.ENUM("new", "triaged", "done", "wontfix", name="feedback_status")
INGEST_STATE = postgresql.ENUM("complete", "partial", "failed", name="feedback_ingest_state")


def upgrade() -> None:
    op.create_table(
        "feedback",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("source_id", sa.Text(), nullable=False),
        sa.Column("kind", KIND, nullable=False),
        sa.Column("status", STATUS, server_default="new", nullable=False),
        sa.Column("comment", sa.Text(), nullable=True),
        sa.Column("reporter_email", sa.Text(), nullable=True),
        sa.Column("reporter_first_name", sa.Text(), nullable=True),
        sa.Column("reporter_last_name", sa.Text(), nullable=True),
        sa.Column("app_version", sa.Text(), nullable=True),
        sa.Column("build_number", sa.Text(), nullable=True),
        sa.Column("build_bundle_id", sa.Text(), nullable=True),
        sa.Column("device_model", sa.Text(), nullable=True),
        sa.Column("device_family", sa.Text(), nullable=True),
        sa.Column("device_platform", sa.Text(), nullable=True),
        sa.Column("app_platform", sa.Text(), nullable=True),
        sa.Column("os_version", sa.Text(), nullable=True),
        sa.Column("architecture", sa.Text(), nullable=True),
        sa.Column("locale", sa.Text(), nullable=True),
        sa.Column("time_zone", sa.Text(), nullable=True),
        sa.Column("connection_type", sa.Text(), nullable=True),
        sa.Column("paired_apple_watch", sa.Text(), nullable=True),
        sa.Column("battery_percent", sa.Integer(), nullable=True),
        sa.Column("screen_width_pt", sa.Integer(), nullable=True),
        sa.Column("screen_height_pt", sa.Integer(), nullable=True),
        sa.Column("app_uptime_ms", sa.BigInteger(), nullable=True),
        sa.Column("disk_bytes_available", sa.BigInteger(), nullable=True),
        sa.Column("disk_bytes_total", sa.BigInteger(), nullable=True),
        sa.Column("submitted_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("received_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.Column("source_data", postgresql.JSONB(astext_type=sa.Text()), nullable=False),
        sa.Column("missed_delivery", sa.Boolean(), server_default="false", nullable=False),
        sa.Column("missed_counted_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("webhook_event_id", sa.Text(), nullable=True),
        sa.Column("ingest_state", INGEST_STATE, server_default="complete", nullable=False),
        sa.Column("ingest_attempts", sa.Integer(), server_default="1", nullable=False),
        sa.Column("ingest_error", sa.Text(), nullable=True),
        sa.Column("note", sa.Text(), nullable=True),
        sa.Column("issue_url", sa.Text(), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.CheckConstraint("issue_url ~ '^https?://'", name="ck_feedback_issue_url"),
        sa.PrimaryKeyConstraint("id"),
        sa.UniqueConstraint("source", "source_id", name="uq_feedback_source_id"),
    )
    # The list order (scanned backwards) and the status filter; the table stays small.
    op.create_index("ix_feedback_submitted", "feedback", ["submitted_at", "id"])
    op.create_index("ix_feedback_status_submitted", "feedback", ["status", "submitted_at", "id"])
    op.create_table(
        "feedback_screenshots",
        sa.Column("feedback_id", sa.Uuid(), nullable=False),
        sa.Column("position", sa.Integer(), nullable=False),
        sa.Column("width", sa.Integer(), nullable=True),
        sa.Column("height", sa.Integer(), nullable=True),
        sa.Column("content_type", sa.Text(), nullable=True),
        sa.Column("byte_size", sa.Integer(), nullable=True),
        sa.Column("sha256", sa.Text(), nullable=True),
        sa.Column("data", sa.LargeBinary(), nullable=True),
        sa.Column("error", sa.Text(), nullable=True),
        sa.CheckConstraint("(data IS NULL) <> (error IS NULL)", name="ck_feedback_screenshot_data_or_error"),
        sa.ForeignKeyConstraint(["feedback_id"], ["feedback.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("feedback_id", "position"),
    )
    op.create_table(
        "feedback_crash_logs",
        sa.Column("feedback_id", sa.Uuid(), nullable=False),
        sa.Column("log_text", sa.Text(), nullable=False),
        sa.Column("truncated", sa.Boolean(), nullable=False),
        sa.Column("fetched_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.ForeignKeyConstraint(["feedback_id"], ["feedback.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("feedback_id"),
    )
    op.create_table(
        "feedback_webhook_events",
        sa.Column("event_id", sa.Text(), nullable=False),
        sa.Column("source", sa.Text(), nullable=False),
        sa.Column("source_id", sa.Text(), nullable=False),
        sa.Column("event_type", sa.Text(), nullable=False),
        sa.Column("received_at", sa.DateTime(timezone=True), server_default=sa.text("now()"), nullable=False),
        sa.PrimaryKeyConstraint("event_id"),
    )
    op.create_index(
        "ix_feedback_webhook_events_source_id", "feedback_webhook_events", ["source", "source_id"]
    )


def downgrade() -> None:
    op.drop_index("ix_feedback_webhook_events_source_id", table_name="feedback_webhook_events")
    op.drop_table("feedback_webhook_events")
    op.drop_table("feedback_crash_logs")
    op.drop_table("feedback_screenshots")
    op.drop_index("ix_feedback_status_submitted", table_name="feedback")
    op.drop_index("ix_feedback_submitted", table_name="feedback")
    op.drop_table("feedback")
    INGEST_STATE.drop(op.get_bind())
    STATUS.drop(op.get_bind())
    KIND.drop(op.get_bind())
