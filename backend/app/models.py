"""SQLAlchemy ORM models.

Topic versions are immutable snapshots of a topic's question config. Every
entry is pinned to the version it was recorded against, so historic answers
always remain interpretable even as a topic evolves.
"""

from __future__ import annotations

import enum
from datetime import datetime
from typing import Any
from uuid import UUID, uuid4

from sqlalchemy import (
    BigInteger,
    Boolean,
    CheckConstraint,
    DateTime,
    Double,
    Enum,
    ForeignKey,
    Identity,
    Index,
    Integer,
    LargeBinary,
    String,
    Text,
    UniqueConstraint,
    func,
    text,
)
from sqlalchemy.dialects.postgresql import ARRAY, JSONB
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship


class Base(DeclarativeBase):
    pass


class TopicStatus(enum.StrEnum):
    active = "active"
    archived = "archived"


class Channel(enum.StrEnum):
    """How an entry reached the system. Set server-side."""

    ui = "ui"
    api = "api"
    mcp = "mcp"
    ios = "ios"


class Topic(Base):
    __tablename__ = "topics"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    slug: Mapped[str] = mapped_column(String(64), unique=True)
    name: Mapped[str] = mapped_column(String(200))
    description: Mapped[str] = mapped_column(Text, default="")
    status: Mapped[TopicStatus] = mapped_column(
        Enum(TopicStatus, name="topic_status", native_enum=True), default=TopicStatus.active
    )
    current_version: Mapped[int] = mapped_column(Integer, default=1)
    # Bumped on every change to the topic's own fields (optimistic concurrency, see feed).
    revision: Mapped[int] = mapped_column(Integer, default=1, server_default="1")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )
    archived_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    # Validated Schedule payload (not versioned); null = unscheduled.
    schedule: Mapped[dict[str, Any] | None] = mapped_column(JSONB, default=None)
    # When the schedule was last set/changed: the reference point for due status.
    schedule_updated_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    # due_since of the last slot a push notification was sent for (scheduler dedupe).
    last_notified_due_since: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    # T2-M3: appearance (docs/specs/appearance.md §1.2; validated by services/appearance.py).
    # Not versioned: a PATCH bumps `revision`. A colour name, the stored emoji (NFC, <= 16 code
    # points) and the tags list (stored spelling; `?tag=` matches it exactly).
    color: Mapped[str | None] = mapped_column(String(16), default=None)
    icon: Mapped[str | None] = mapped_column(String(16), default=None)
    tags: Mapped[list[str]] = mapped_column(JSONB, default=list, server_default=text("'[]'::jsonb"))
    # end T2-M3

    versions: Mapped[list[TopicVersion]] = relationship(
        back_populates="topic", cascade="all, delete-orphan", order_by="TopicVersion.version"
    )

    __table_args__ = (Index("ix_topics_status_updated", "status", "updated_at"),)


class TopicVersion(Base):
    __tablename__ = "topic_versions"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    topic_id: Mapped[UUID] = mapped_column(ForeignKey("topics.id", ondelete="CASCADE"))
    version: Mapped[int] = mapped_column(Integer)
    # Validated QuestionSet.questions payload (list of question dicts).
    questions: Mapped[list[dict[str, Any]]] = mapped_column(JSONB)
    change_note: Mapped[str] = mapped_column(Text, default="")
    # Validated Timer payload ({steps: [...]}); null = not timed (timers.md §2.1).
    timer: Mapped[dict[str, Any] | None] = mapped_column(JSONB, default=None)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    topic: Mapped[Topic] = relationship(back_populates="versions")

    __table_args__ = (UniqueConstraint("topic_id", "version", name="uq_topic_version"),)


class Entry(Base):
    """A single set of answers recorded against one topic version."""

    __tablename__ = "entries"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    topic_id: Mapped[UUID] = mapped_column(ForeignKey("topics.id", ondelete="CASCADE"))
    topic_version_id: Mapped[UUID] = mapped_column(ForeignKey("topic_versions.id", ondelete="CASCADE"))
    version: Mapped[int] = mapped_column(Integer)
    source: Mapped[str] = mapped_column(String(100))
    channel: Mapped[Channel] = mapped_column(Enum(Channel, name="entry_channel", native_enum=True))
    captured_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    notes: Mapped[str] = mapped_column(Text, default="")
    meta: Mapped[dict[str, str]] = mapped_column(JSONB, default=dict)
    # A finished run's Timing projection; null = untimed entry (timers.md §2.3).
    timing: Mapped[dict[str, Any] | None] = mapped_column(JSONB, default=None)
    # Bad data (run-epic.md §1.4): still listed and counted, left out of every aggregate.
    excluded: Mapped[bool] = mapped_column(Boolean, default=False, server_default=text("false"))
    # Bumped on every update (optimistic concurrency, see feed).
    revision: Mapped[int] = mapped_column(Integer, default=1, server_default="1")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )

    answers: Mapped[list[Answer]] = relationship(
        back_populates="entry", cascade="all, delete-orphan", lazy="selectin", order_by="Answer.position"
    )

    __table_args__ = (
        Index("ix_entries_topic_captured", "topic_id", "captured_at"),
        Index("ix_entries_topic_excluded", "topic_id", "excluded"),
    )


ANSWER_TYPED_VALUE_CHECK = (
    "(question_type = 'int' AND value_int IS NOT NULL"
    " AND value_double IS NULL AND value_str IS NULL AND value_list IS NULL)"
    " OR (question_type = 'double' AND value_double IS NOT NULL"
    " AND value_int IS NULL AND value_str IS NULL AND value_list IS NULL)"
    " OR (question_type = 'str' AND value_str IS NOT NULL"
    " AND value_int IS NULL AND value_double IS NULL AND value_list IS NULL)"
    " OR (question_type = 'enum' AND value_int IS NULL AND value_double IS NULL AND ("
    "(value_str IS NOT NULL AND value_list IS NULL)"
    " OR (value_str IS NULL AND value_list IS NOT NULL AND cardinality(value_list) > 0)))"
)


class Answer(Base):
    """One typed answer. Exactly one value column is populated (by question type).

    Enum answers use ``value_str`` (single-select) or ``value_list`` (multi-select).
    """

    __tablename__ = "answers"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    entry_id: Mapped[UUID] = mapped_column(ForeignKey("entries.id", ondelete="CASCADE"))
    topic_id: Mapped[UUID] = mapped_column(ForeignKey("topics.id", ondelete="CASCADE"))
    question_key: Mapped[str] = mapped_column(String(64))
    question_type: Mapped[str] = mapped_column(String(16))
    position: Mapped[int] = mapped_column(Integer, default=0)
    value_int: Mapped[int | None] = mapped_column(BigInteger, default=None)
    value_double: Mapped[float | None] = mapped_column(Double, default=None)
    value_str: Mapped[str | None] = mapped_column(Text, default=None)
    # Multi-select enum answers (option values, in option order). Never empty.
    value_list: Mapped[list[str] | None] = mapped_column(ARRAY(Text), default=None)

    entry: Mapped[Entry] = relationship(back_populates="answers")

    __table_args__ = (
        UniqueConstraint("entry_id", "question_key", name="uq_answer_entry_key"),
        Index("ix_answers_topic_key", "topic_id", "question_key"),
        CheckConstraint(ANSWER_TYPED_VALUE_CHECK, name="ck_answer_typed_value"),
    )


class RunStatus(enum.StrEnum):
    running = "running"
    paused = "paused"
    finishing = "finishing"
    stopped = "stopped"
    discarded = "discarded"


class RunEventType(enum.StrEnum):
    start = "start"
    next = "next"
    lap = "lap"
    skip = "skip"
    pause = "pause"
    resume = "resume"
    stop = "stop"
    finish = "finish"
    discard = "discard"
    reopen = "reopen"  # timers2.md §3
    remove = "remove"
    move = "move"  # lap-move.md §3.2
    mark = "mark"  # run-epic.md §1.3
    exclude = "exclude"  # run-epic.md §1.4


class Run(Base):
    """One timing session of a timed topic (timers.md §2.2).

    Its id is the start event's id, and the id of the entry it becomes once stopped. The run
    is pinned to the version it started on.
    """

    __tablename__ = "runs"

    id: Mapped[UUID] = mapped_column(primary_key=True)
    topic_id: Mapped[UUID] = mapped_column(ForeignKey("topics.id", ondelete="CASCADE"))
    topic_version_id: Mapped[UUID] = mapped_column(ForeignKey("topic_versions.id", ondelete="CASCADE"))
    version: Mapped[int] = mapped_column(Integer)
    status: Mapped[RunStatus] = mapped_column(Enum(RunStatus, name="run_status", native_enum=True))
    started_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    ended_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    # Timing edited after stop (§3.8).
    edited: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    # == id once the entry exists; null again if it is deleted.
    entry_id: Mapped[UUID | None] = mapped_column(default=None)
    # The fold's output (§4), cached.
    state: Mapped[dict[str, Any]] = mapped_column(JSONB)
    source: Mapped[str] = mapped_column(String(100))
    channel: Mapped[Channel] = mapped_column(Enum(Channel, name="entry_channel", native_enum=True))
    revision: Mapped[int] = mapped_column(Integer, default=1, server_default="1")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )

    __table_args__ = (
        # One open run per topic.
        Index(
            "ux_runs_one_open",
            "topic_id",
            unique=True,
            postgresql_where=text("status IN ('running', 'paused')"),
        ),
    )


class RunEvent(Base):
    """One tap of a run. Its effect (applied or void) is the fold's output, not stored."""

    __tablename__ = "run_events"

    # Client-generated: the idempotency key.
    id: Mapped[UUID] = mapped_column(primary_key=True)
    run_id: Mapped[UUID] = mapped_column(ForeignKey("runs.id", ondelete="CASCADE"))
    # Server arrival order (§4.1).
    arrival: Mapped[int] = mapped_column(BigInteger, Identity())
    type: Mapped[RunEventType] = mapped_column(Enum(RunEventType, name="run_event_type", native_enum=True))
    # Device time of the tap.
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    # next, lap, skip: the open segment's index (§3.2).
    seg: Mapped[int | None] = mapped_column(Integer, default=None)
    # skip: the step being skipped.
    step: Mapped[str | None] = mapped_column(String(64), default=None)
    # resume: the pause event it ends.
    pause_id: Mapped[UUID | None] = mapped_column(default=None)
    # reopen: the stop it reopens; remove: the pause, lap boundary or reopen it voids (timers2.md §3);
    # move: the next, lap, pause or resume whose instant it changes (lap-move.md §3.2).
    target_id: Mapped[UUID | None] = mapped_column(default=None)
    # move: the boundary's new instant.
    to_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    # run-epic.md §1.1. lap: the lap type this lap opens (null: the types rotate).
    lap_type: Mapped[str | None] = mapped_column(Text, default=None)
    # mark: its label and kind (null kind reads "mark").
    label: Mapped[str | None] = mapped_column(Text, default=None)
    kind: Mapped[str | None] = mapped_column(Text, default=None)
    # exclude: the flag it sets on its target's segment.
    excluded: Mapped[bool | None] = mapped_column(Boolean, default=None)
    # reopen: "pause" (or null) or "active" (§1.6).
    gap: Mapped[str | None] = mapped_column(Text, default=None)
    # stop: true on an automatic end, which only the server stores (§1.6).
    auto: Mapped[bool | None] = mapped_column(Boolean, default=None)
    # stop/finish: answers, notes, meta; start: version.
    payload: Mapped[dict[str, Any]] = mapped_column(JSONB, default=dict, server_default="{}")
    source: Mapped[str] = mapped_column(String(100))
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (Index("ix_run_events_run", "run_id", "arrival"),)


class RunAlias(Base):
    """A losing start's run id, merged into another open run of the same topic (§4.5)."""

    __tablename__ = "run_aliases"

    id: Mapped[UUID] = mapped_column(primary_key=True)
    run_id: Mapped[UUID] = mapped_column(ForeignKey("runs.id", ondelete="CASCADE"))


class LiveActivityToken(Base):
    """A Live Activity push token (timers.md §10.3): separate from ``apns_devices``, so a failed
    send drops only this row."""

    __tablename__ = "live_activity_tokens"

    token: Mapped[str] = mapped_column(Text, primary_key=True)  # lower-case hex
    kind: Mapped[str] = mapped_column(Text)
    # The APNs device token of the phone that owns it.
    device_token: Mapped[str] = mapped_column(Text)
    environment: Mapped[str] = mapped_column(Text)
    # Update tokens: the topic, and the run it was registered for.
    topic_id: Mapped[UUID | None] = mapped_column(default=None)
    run_id: Mapped[UUID | None] = mapped_column(default=None)
    # The registering app's API level (X-QuickR-Client; 0 when absent): no pushes below the iOS
    # minimum (docs/specs/client-versions.md §3.4).
    client_level: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        CheckConstraint("kind IN ('start', 'update')", name="ck_live_activity_tokens_kind"),
        CheckConstraint(
            "environment IN ('sandbox', 'production')", name="ck_live_activity_tokens_environment"
        ),
        Index("ix_live_activity_tokens_run", "run_id"),
        Index("ix_live_activity_tokens_topic", "topic_id"),
        Index("ix_live_activity_tokens_device", "device_token"),
    )


class PushSubscription(Base):
    """A browser Web Push subscription. Upserted by endpoint."""

    __tablename__ = "push_subscriptions"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    endpoint: Mapped[str] = mapped_column(Text, unique=True)
    p256dh: Mapped[str] = mapped_column(Text)
    auth: Mapped[str] = mapped_column(Text)
    user_agent: Mapped[str | None] = mapped_column(Text, default=None)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    last_success_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    failure_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")


class ApnsDevice(Base):
    """An iOS app install's APNs device token. Upserted by token on every launch."""

    __tablename__ = "apns_devices"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    token: Mapped[str] = mapped_column(Text, unique=True)  # lower-case hex
    # Which APNs host the token belongs to (a plain CHECK, not another PG enum).
    environment: Mapped[str] = mapped_column(String(16))
    bundle_id: Mapped[str | None] = mapped_column(String(155), default=None)
    app_version: Mapped[str | None] = mapped_column(String(64), default=None)
    device_name: Mapped[str | None] = mapped_column(String(200), default=None)
    # The app's API level at its last registration (X-QuickR-Client; 0 when absent): a device
    # below the iOS minimum gets display-only reminders (docs/specs/client-versions.md §3.4).
    client_level: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )
    last_success_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    failure_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")

    __table_args__ = (
        CheckConstraint("environment IN ('sandbox', 'production')", name="ck_apns_devices_environment"),
    )


class PushSlotDelivery(Base):
    """Progress of one due slot's fan-out: this target's send finished (sent or failed).

    Written by a scheduler tick whose budget ran out mid-topic, so the next tick resumes
    with the targets not yet reached instead of starting over. Rows go when the slot is
    marked notified, or after a couple of days. ``target_id`` is an ``apns_devices`` or
    ``push_subscriptions`` id (no foreign key: two tables, and a gone target is harmless).
    """

    __tablename__ = "push_slot_deliveries"

    topic_id: Mapped[UUID] = mapped_column(ForeignKey("topics.id", ondelete="CASCADE"), primary_key=True)
    due_since: Mapped[datetime] = mapped_column(DateTime(timezone=True), primary_key=True)
    target_kind: Mapped[str] = mapped_column(String(8), primary_key=True)
    target_id: Mapped[UUID] = mapped_column(primary_key=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (
        CheckConstraint("target_kind IN ('web', 'apns')", name="ck_push_slot_deliveries_target_kind"),
    )


class AppSetting(Base):
    """Small key/value store for server state that must survive restarts (e.g. generated VAPID keys)."""

    __tablename__ = "app_settings"

    key: Mapped[str] = mapped_column(Text, primary_key=True)
    value: Mapped[str] = mapped_column(Text)


class FeedKind(enum.StrEnum):
    """What a change-feed row refers to."""

    entry = "entry"
    topic = "topic"
    version = "version"
    run = "run"


class FeedOp(enum.StrEnum):
    upsert = "upsert"
    delete = "delete"


class ChangeLog(Base):
    """The change feed: one row per mutation, written in the mutation's transaction.

    ``seq`` is allocated while holding the feed advisory lock (``app.services.feed``), so
    seq order is commit order and a reader never sees seq N+1 without seq N.
    """

    __tablename__ = "change_log"

    seq: Mapped[int] = mapped_column(BigInteger, primary_key=True, autoincrement=True)
    kind: Mapped[FeedKind] = mapped_column(Enum(FeedKind, name="feed_kind", native_enum=True))
    op: Mapped[FeedOp] = mapped_column(Enum(FeedOp, name="feed_op", native_enum=True))
    entity_id: Mapped[UUID] = mapped_column()
    topic_id: Mapped[UUID] = mapped_column()
    at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class DeletedId(Base):
    """Permanent tombstone: a deleted id is never reused (a replayed create gets 409).

    Keyed by ``(kind, id)``: ids are only unique per table (entry ids are client-chosen).
    """

    __tablename__ = "deleted_ids"

    kind: Mapped[FeedKind] = mapped_column(
        Enum(FeedKind, name="feed_kind", native_enum=True), primary_key=True
    )
    id: Mapped[UUID] = mapped_column(primary_key=True)
    # Null when an entry id was reserved before the server ever saw the entry.
    topic_id: Mapped[UUID | None] = mapped_column(default=None)
    deleted_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


# --- TestFlight feedback (docs/specs/feedback.md §2) -------------------------------------


class FeedbackSourceName(enum.StrEnum):
    """Where feedback comes from. Stored as text (no PG enum), so a new source needs no enum
    migration; validated here and in the API schemas."""

    testflight = "testflight"


class FeedbackKind(enum.StrEnum):
    """What a feedback item is. Extensible per source: TestFlight has these two; a future source
    may add values (``text``, ``review``) with an enum migration."""

    screenshot = "screenshot"
    crash = "crash"


class FeedbackStatus(enum.StrEnum):
    new = "new"
    triaged = "triaged"
    done = "done"
    wontfix = "wontfix"


class FeedbackIngestState(enum.StrEnum):
    complete = "complete"
    partial = "partial"
    failed = "failed"


class Feedback(Base):
    """One feedback item from a source (TestFlight: a screenshot with a comment, or a crash)."""

    __tablename__ = "feedback"

    id: Mapped[UUID] = mapped_column(primary_key=True, default=uuid4)
    source: Mapped[str] = mapped_column(Text)  # a FeedbackSourceName value
    # The source's own id for the item (TestFlight: Apple's submission id): with ``source``, the
    # ingest dedupe key.
    source_id: Mapped[str] = mapped_column(Text)
    kind: Mapped[FeedbackKind] = mapped_column(Enum(FeedbackKind, name="feedback_kind", native_enum=True))
    status: Mapped[FeedbackStatus] = mapped_column(
        Enum(FeedbackStatus, name="feedback_status", native_enum=True),
        default=FeedbackStatus.new,
        server_default="new",
    )
    comment: Mapped[str | None] = mapped_column(Text, default=None)
    reporter_email: Mapped[str | None] = mapped_column(Text, default=None)
    reporter_first_name: Mapped[str | None] = mapped_column(Text, default=None)
    reporter_last_name: Mapped[str | None] = mapped_column(Text, default=None)
    app_version: Mapped[str | None] = mapped_column(Text, default=None)
    build_number: Mapped[str | None] = mapped_column(Text, default=None)
    build_bundle_id: Mapped[str | None] = mapped_column(Text, default=None)
    # Apple's attributes verbatim (its enum strings such as WIFI, IPHONE, IOS as given).
    device_model: Mapped[str | None] = mapped_column(Text, default=None)
    device_family: Mapped[str | None] = mapped_column(Text, default=None)
    device_platform: Mapped[str | None] = mapped_column(Text, default=None)
    app_platform: Mapped[str | None] = mapped_column(Text, default=None)
    os_version: Mapped[str | None] = mapped_column(Text, default=None)
    architecture: Mapped[str | None] = mapped_column(Text, default=None)
    locale: Mapped[str | None] = mapped_column(Text, default=None)
    time_zone: Mapped[str | None] = mapped_column(Text, default=None)
    connection_type: Mapped[str | None] = mapped_column(Text, default=None)
    paired_apple_watch: Mapped[str | None] = mapped_column(Text, default=None)
    battery_percent: Mapped[int | None] = mapped_column(Integer, default=None)
    screen_width_pt: Mapped[int | None] = mapped_column(Integer, default=None)
    screen_height_pt: Mapped[int | None] = mapped_column(Integer, default=None)
    app_uptime_ms: Mapped[int | None] = mapped_column(BigInteger, default=None)
    disk_bytes_available: Mapped[int | None] = mapped_column(BigInteger, default=None)
    disk_bytes_total: Mapped[int | None] = mapped_column(BigInteger, default=None)
    submitted_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())
    # A small document owned by the source (its shape is in the spec; at most 64 KiB serialised).
    source_data: Mapped[dict[str, Any]] = mapped_column(JSONB)
    # Missed-delivery accounting (§6.3): reconcile stored it and the webhook never announced it.
    missed_delivery: Mapped[bool] = mapped_column(Boolean, default=False, server_default="false")
    missed_counted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), default=None)
    webhook_event_id: Mapped[str | None] = mapped_column(Text, default=None)
    ingest_state: Mapped[FeedbackIngestState] = mapped_column(
        Enum(FeedbackIngestState, name="feedback_ingest_state", native_enum=True),
        default=FeedbackIngestState.complete,
        server_default="complete",
    )
    ingest_attempts: Mapped[int] = mapped_column(Integer, default=1, server_default="1")
    ingest_error: Mapped[str | None] = mapped_column(Text, default=None)
    # Triage: set by people (and agents they ask), never by ingest.
    note: Mapped[str | None] = mapped_column(Text, default=None)
    issue_url: Mapped[str | None] = mapped_column(Text, default=None)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), onupdate=func.now()
    )

    __table_args__ = (
        UniqueConstraint("source", "source_id", name="uq_feedback_source_id"),
        CheckConstraint("issue_url ~ '^https?://'", name="ck_feedback_issue_url"),
        Index("ix_feedback_submitted", "submitted_at", "id"),
        Index("ix_feedback_status_submitted", "status", "submitted_at", "id"),
    )


class FeedbackScreenshot(Base):
    """One image of a screenshot submission: its bytes, or why there are none (``error``)."""

    __tablename__ = "feedback_screenshots"

    feedback_id: Mapped[UUID] = mapped_column(ForeignKey("feedback.id", ondelete="CASCADE"), primary_key=True)
    position: Mapped[int] = mapped_column(Integer, primary_key=True)  # the index in Apple's array
    width: Mapped[int | None] = mapped_column(Integer, default=None)
    height: Mapped[int | None] = mapped_column(Integer, default=None)
    content_type: Mapped[str | None] = mapped_column(Text, default=None)  # sniffed from the bytes
    byte_size: Mapped[int | None] = mapped_column(Integer, default=None)
    sha256: Mapped[str | None] = mapped_column(Text, default=None)
    # Never loaded by a list query: only the image endpoint reads it.
    data: Mapped[bytes | None] = mapped_column(LargeBinary, default=None, deferred=True)
    error: Mapped[str | None] = mapped_column(Text, default=None)

    __table_args__ = (
        CheckConstraint("(data IS NULL) <> (error IS NULL)", name="ck_feedback_screenshot_data_or_error"),
    )


class FeedbackCrashLog(Base):
    __tablename__ = "feedback_crash_logs"

    feedback_id: Mapped[UUID] = mapped_column(ForeignKey("feedback.id", ondelete="CASCADE"), primary_key=True)
    log_text: Mapped[str] = mapped_column(Text)
    truncated: Mapped[bool] = mapped_column(Boolean)
    fetched_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())


class FeedbackWebhookEvent(Base):
    """A signed event a source's webhook received (TestFlight's: what tells a missed delivery from
    a failed fetch, §6.3)."""

    __tablename__ = "feedback_webhook_events"

    event_id: Mapped[str] = mapped_column(Text, primary_key=True)
    source: Mapped[str] = mapped_column(Text)
    source_id: Mapped[str] = mapped_column(Text)
    event_type: Mapped[str] = mapped_column(Text)
    received_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), server_default=func.now())

    __table_args__ = (Index("ix_feedback_webhook_events_source_id", "source", "source_id"),)
