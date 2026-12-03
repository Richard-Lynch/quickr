"""TestFlight feedback on the wire (docs/specs/feedback.md §9.2, §9.3).

Every item has the basics (``id``, ``kind``, ``submitted_at``, ``status``, ``summary``); every
other field belongs to one group, whose key is always present and null unless the request
asked for it (``include``). List, get and MCP share the rule and the models.
"""

from __future__ import annotations

import re
from datetime import datetime
from typing import Any, Literal
from uuid import UUID

from pydantic import ConfigDict, Field, field_validator

from app.schemas.base import StrictModel

FeedbackKind = Literal["screenshot", "crash"]
FeedbackStatus = Literal["new", "triaged", "done", "wontfix"]
FeedbackInclude = Literal[
    "comment", "device", "build", "tester", "triage", "screenshots", "crash_log", "source", "raw", "all"
]
FeedbackIngestState = Literal["complete", "partial", "failed"]
FeedbackScreenshotError = Literal["too_large", "unsupported_type", "download_failed"]

# Every group but raw: what include=all means.
ALL_GROUPS: frozenset[str] = frozenset(
    {"comment", "device", "build", "tester", "triage", "screenshots", "crash_log", "source"}
)
MAX_NOTE_LENGTH = 4000
MAX_ISSUE_URL_LENGTH = 2048
_ISSUE_URL = re.compile(r"https?://\S+")


def expand_include(include: list[FeedbackInclude] | None) -> frozenset[str]:
    """The requested groups (``all`` is every group except ``raw``)."""
    groups: set[str] = set(include or [])
    if "all" in groups:
        groups |= ALL_GROUPS
    groups.discard("all")
    return frozenset(groups)


class FeedbackOutModel(StrictModel):
    # Output models keep strings exactly as stored: comments, notes and crash logs are not stripped.
    model_config = ConfigDict(str_strip_whitespace=False)


class FeedbackComment(FeedbackOutModel):
    text: str | None


class FeedbackDevice(FeedbackOutModel):
    model: str | None
    family: str | None
    platform: str | None
    app_platform: str | None
    os_version: str | None
    architecture: str | None
    locale: str | None
    time_zone: str | None
    connection_type: str | None
    paired_apple_watch: str | None
    battery_percent: int | None
    screen_width_pt: int | None
    screen_height_pt: int | None
    app_uptime_ms: int | None
    disk_bytes_available: int | None
    disk_bytes_total: int | None


class FeedbackBuild(FeedbackOutModel):
    app_version: str | None
    build_number: str | None
    bundle_id: str | None


class FeedbackTester(FeedbackOutModel):
    email: str | None
    first_name: str | None
    last_name: str | None


class FeedbackTriage(FeedbackOutModel):
    note: str | None
    issue_url: str | None
    updated_at: datetime


class FeedbackScreenshot(FeedbackOutModel):
    index: int
    available: bool
    url: str | None = Field(
        description="Same-origin path of the image (GET returns its bytes); null when not available."
    )
    width: int | None
    height: int | None
    content_type: str | None
    byte_size: int | None
    error: FeedbackScreenshotError | None


class FeedbackCrashLog(FeedbackOutModel):
    text: str | None = Field(description="Null for screenshots, or when Apple no longer had the log.")
    truncated: bool


class FeedbackSource(FeedbackOutModel):
    asc_id: str
    received_at: datetime
    ingest_state: FeedbackIngestState
    ingest_error: str | None
    webhook_event_id: str | None


class FeedbackOut(FeedbackOutModel):
    """One feedback item: the basics, and each group null unless requested with ``include``."""

    id: UUID
    kind: FeedbackKind
    submitted_at: datetime
    status: FeedbackStatus
    summary: str = Field(description="The comment's first non-blank line, at most 140 characters (+ '…').")
    comment: FeedbackComment | None = None
    device: FeedbackDevice | None = None
    build: FeedbackBuild | None = None
    tester: FeedbackTester | None = None
    triage: FeedbackTriage | None = None
    screenshots: list[FeedbackScreenshot] | None = None
    crash_log: FeedbackCrashLog | None = None
    source: FeedbackSource | None = None
    raw: dict[str, Any] | None = Field(None, description="Apple's resource as received (include=raw only).")


class FeedbackPage(FeedbackOutModel):
    items: list[FeedbackOut]
    next_cursor: str | None = Field(description="Pass as `cursor` for the next page; null on the last.")


class FeedbackUpdate(StrictModel):
    """Triage. Absent fields are unchanged; ``note`` null or "" clears it, ``issue_url`` null
    clears it. Set ``issue_url`` only when a person asks for it."""

    # Absent = unchanged (None), but never null on the wire: a plain Literal keeps the schema
    # non-nullable and the error locations free of union tags.
    status: FeedbackStatus = None  # type: ignore[assignment]
    note: str | None = Field(None, max_length=MAX_NOTE_LENGTH)
    issue_url: str | None = Field(None, max_length=MAX_ISSUE_URL_LENGTH, description="An http(s) URL.")

    @field_validator("status", mode="before")
    @classmethod
    def _status_not_null(cls, v: object) -> object:
        # Runs only for a value that was sent (validate_default is off): an explicit null is a 422.
        if v is None:
            raise ValueError("status can't be null; omit it to leave it unchanged")
        return v

    @field_validator("issue_url")
    @classmethod
    def _http_url(cls, v: str | None) -> str | None:
        if v is not None and not _ISSUE_URL.fullmatch(v):
            raise ValueError("must be an http:// or https:// URL without whitespace")
        return v
