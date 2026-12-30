"""Request/response models for the HTTP API and MCP tools."""

from __future__ import annotations

import re
from datetime import UTC, datetime, timedelta
from functools import lru_cache
from typing import Annotated, Any, Literal, Self
from uuid import UUID
from zoneinfo import available_timezones

from pydantic import (
    AfterValidator,
    AwareDatetime,
    Field,
    StrictBool,
    StrictInt,
    StringConstraints,
    WithJsonSchema,
    field_validator,
    model_validator,
)
from pydantic_core import PydanticCustomError

from app.models import Channel, TopicStatus
from app.push_guard import PushEndpointRejected, check_endpoint
from app.schemas.base import FieldIssue, Problem, StrictModel, field_error
from app.schemas.limits import (
    APNS_TOKEN_PATTERN,
    BUNDLE_ID_PATTERN,
    CAPTURED_AT_MAX_FUTURE_HOURS,
    CAPTURED_AT_MIN,
    INTERVAL_MAX_MINUTES,
    INTERVAL_MIN_MINUTES,
    LIVE_ACTIVITY_TOKEN_PATTERN,
    MAX_ALERTS,
    MAX_APP_VERSION_LENGTH,
    MAX_CHANGE_NOTE_LENGTH,
    MAX_DECIMALS,
    MAX_DESCRIPTION_LENGTH,
    MAX_DEVICE_NAME_LENGTH,
    MAX_ENUM_OPTIONS,
    MAX_EXPR_LENGTH,
    MAX_HELP_TEXT_LENGTH,
    MAX_ICON_LENGTH,
    MAX_LABEL_LENGTH,
    MAX_LAP_TYPES,
    MAX_META_ENTRIES,
    MAX_META_KEY_LENGTH,
    MAX_META_VALUE_LENGTH,
    MAX_NOTES_LENGTH,
    MAX_PUSH_ENDPOINT_LENGTH,
    MAX_PUSH_KEY_LENGTH,
    MAX_QUESTIONS,
    MAX_RUN_EVENTS,
    MAX_SHORT_LABEL_LENGTH,
    MAX_SOURCE_LENGTH,
    MAX_STEPS,
    MAX_STR_LENGTH,
    MAX_TAG_LENGTH,
    MAX_TAGS,
    MAX_TIMEZONE_LENGTH,
    MAX_TOPIC_NAME_LENGTH,
    MAX_UNIT_LENGTH,
    MAX_USER_AGENT_LENGTH,
    MAX_VAR_NAME_LENGTH,
    MAX_VARIABLES,
    SCHEDULE_MAX_TIMES,
    SLUG_PATTERN,
    TIME_PATTERN,
)
from app.schemas.questions import (
    KEY_PATTERN,
    AnswerValue,
    Question,
    QuestionKey,
    QuestionList,
    ShortLabel,
    Timer,
)
from app.services import appearance as appearance_svc
from app.services.appearance import COLOR_NAMES, ColorName

__all__ = ["FieldIssue", "Problem", "QuestionList"]

_SLUG_RE = re.compile(SLUG_PATTERN)
_TIME_RE = re.compile(TIME_PATTERN)


def _check_slug(v: str) -> str:
    if not _SLUG_RE.fullmatch(v):
        raise PydanticCustomError(
            "slug_format",
            "must start with a lowercase letter or digit and contain only lowercase letters, digits "
            "and hyphens (at most 64 characters)",
        )
    return v


Slug = Annotated[
    str,
    AfterValidator(_check_slug),
    Field(json_schema_extra={"pattern": SLUG_PATTERN}, examples=["sleep-log"]),
]
TopicName = Annotated[str, Field(min_length=1, max_length=MAX_TOPIC_NAME_LENGTH)]
Description = Annotated[str, Field(max_length=MAX_DESCRIPTION_LENGTH)]
Source = Annotated[
    str,
    Field(
        min_length=1,
        max_length=MAX_SOURCE_LENGTH,
        description="Free-form origin of the data, e.g. 'iphone', 'garmin-sync', 'claude'.",
    ),
]
Notes = Annotated[str, Field(max_length=MAX_NOTES_LENGTH)]
Meta = Annotated[
    dict[
        Annotated[str, Field(min_length=1, max_length=MAX_META_KEY_LENGTH)],
        Annotated[str, Field(max_length=MAX_META_VALUE_LENGTH)],
    ],
    Field(max_length=MAX_META_ENTRIES, description="Arbitrary string key/value metadata."),
]


# ---------------------------------------------------------------------------
# Schedules
# ---------------------------------------------------------------------------


@lru_cache(maxsize=1)
def _timezones() -> frozenset[str]:
    return frozenset(available_timezones())


def _check_timezone(v: str) -> str:
    if v not in _timezones():
        raise PydanticCustomError("timezone", "unknown IANA timezone (e.g. 'Europe/London', 'UTC')")
    return v


def _check_time(v: str) -> str:
    if not _TIME_RE.fullmatch(v):
        raise PydanticCustomError("time_format", "must be a 24-hour time HH:MM, e.g. '08:00'")
    return v


Timezone = Annotated[
    str,
    Field(
        min_length=1,
        max_length=MAX_TIMEZONE_LENGTH,
        examples=["Europe/London"],
        description="IANA timezone the schedule is evaluated in.",
    ),
    AfterValidator(_check_timezone),
]
TimeOfDay = Annotated[
    str, AfterValidator(_check_time), Field(json_schema_extra={"pattern": TIME_PATTERN}, examples=["08:00"])
]
IsoWeekday = Annotated[StrictInt, Field(ge=1, le=7, description="ISO weekday: 1 = Monday ... 7 = Sunday.")]
Notify = Annotated[StrictBool, Field(description="Send a push notification when the topic becomes due.")]


class DailySchedule(StrictModel):
    """Due at fixed local times on selected weekdays."""

    kind: Literal["daily"] = "daily"
    times: Annotated[
        list[TimeOfDay],
        Field(min_length=1, max_length=SCHEDULE_MAX_TIMES, description="Local times; stored sorted."),
    ]
    days: Annotated[list[IsoWeekday], Field(min_length=1, max_length=7)] = [1, 2, 3, 4, 5, 6, 7]
    timezone: Timezone
    notify: Notify = True

    @model_validator(mode="after")
    def _normalise(self) -> Self:
        for i, t in enumerate(self.times):
            if t in self.times[:i]:
                raise field_error(f"times.{i}", f"duplicate time '{t}'")
        for i, d in enumerate(self.days):
            if d in self.days[:i]:
                raise field_error(f"days.{i}", f"duplicate day {d}")
        self.times = sorted(self.times)
        self.days = sorted(self.days)
        return self


class IntervalSchedule(StrictModel):
    """Due ``every_minutes`` after the latest entry."""

    kind: Literal["interval"] = "interval"
    every_minutes: Annotated[StrictInt, Field(ge=INTERVAL_MIN_MINUTES, le=INTERVAL_MAX_MINUTES)]
    timezone: Timezone
    notify: Notify = True


Schedule = Annotated[DailySchedule | IntervalSchedule, Field(discriminator="kind")]


class DueStatus(StrictModel):
    """Whether a scheduled topic is waiting for an entry. Computed server-side."""

    is_due: bool
    due_since: datetime | None = Field(description="Start of the slot/interval that is overdue.")
    next_due_at: datetime | None = Field(description="When the topic next becomes due.")
    last_entry_at: datetime | None


ExpectedRevision = Annotated[
    StrictInt | None,
    Field(
        ge=1,
        description="Optional optimistic-concurrency guard: the revision this change was based on. "
        "When it no longer matches, the change is rejected with 409 stale_revision.",
    ),
]


# T2-M3: topic appearance (docs/specs/appearance.md §1.1, §1.3, §2; services/appearance.py)
def _not_nullable_late(schema: dict[str, Any]) -> None:
    """``_not_nullable`` (defined with ``EntryUpdate``, below), looked up when the schema is built."""
    _not_nullable(schema)


# ---------------------------------------------------------------------------
# Appearance
# ---------------------------------------------------------------------------


def _check_icon(v: str) -> str:
    try:
        return appearance_svc.check_icon(v)
    except appearance_svc.AppearanceError as exc:
        raise field_error("", exc.message, "icon") from None


def _check_tags(v: list[str]) -> list[str]:
    try:
        return appearance_svc.check_tags(v)
    except appearance_svc.AppearanceError as exc:
        raise field_error("" if exc.index is None else str(exc.index), exc.message, "tags") from None


# Not stripped (unlike every other string): " 🚬" is refused, as both clients refuse it.
IconValue = Annotated[
    str,
    StringConstraints(strip_whitespace=False),
    AfterValidator(_check_icon),
    Field(
        examples=["🚬"],
        description="One emoji (one grapheme cluster that starts as an emoji: a pictograph, a flag or a "
        f"keycap), at most {MAX_ICON_LENGTH} code points. Stored NFC, with U+FE0F added after a "
        "text-presentation pictograph.",
    ),
]
Tags = Annotated[
    list[str],
    AfterValidator(_check_tags),
    Field(
        description=f"At most {MAX_TAGS} labels, each trimmed with inner whitespace collapsed, 1-"
        f"{MAX_TAG_LENGTH} characters, no control characters, unique ignoring case; order kept.",
    ),
]


class TopicIcon(StrictModel):
    kind: Literal["emoji"] = Field(description="Only emoji for now; more kinds may be added.")
    value: IconValue


class TopicAppearance(StrictModel):
    """A topic's colour, emoji and tags. Always present on a topic (defaults: null, null, [])."""

    color: ColorName | None = Field(
        default=None, description=f"One of the palette's names: {', '.join(COLOR_NAMES)}."
    )
    icon: TopicIcon | None = None
    tags: Tags = []


class AppearanceUpdate(StrictModel):
    """Partial appearance update: an omitted field is unchanged; ``color: null`` and ``icon: null``
    clear; ``tags: []`` clears the tags."""

    color: ColorName | None = Field(default=None, description="null clears the colour.")
    icon: TopicIcon | None = Field(default=None, description="null clears the icon.")
    tags: Tags | None = Field(
        default=None, json_schema_extra=_not_nullable_late, description="Replaces the tags; [] clears them."
    )

    @field_validator("tags", mode="before")
    @classmethod
    def _tags_not_null(cls, v: object) -> object:
        if v is None:
            raise PydanticCustomError("tags_null", "send [] to clear the tags")
        return v


# end T2-M3


# ---------------------------------------------------------------------------
# Topics
# ---------------------------------------------------------------------------


class TopicCreate(StrictModel):
    name: TopicName
    slug: Slug | None = Field(default=None, description="Derived from name when omitted.")
    description: Description = ""
    questions: QuestionList
    schedule: Schedule | None = Field(default=None, description="When entries are expected (optional).")
    timer: Timer | None = Field(
        default=None, description="Makes the topic timed (optional; null: not timed)."
    )
    # T2-M3
    appearance: TopicAppearance | None = Field(
        default=None, description="Colour, emoji and tags (optional; null: none of them)."
    )
    # end T2-M3


class TopicUpdate(StrictModel):
    """Metadata-only update. Omitted fields are unchanged; ``schedule: null`` clears the schedule.

    Questions change via versions.
    """

    name: TopicName | None = None
    slug: Slug | None = None
    description: Description | None = None
    schedule: Schedule | None = None
    expected_revision: ExpectedRevision = None
    # T2-M3: optional but not nullable, like EntryUpdate.timing
    appearance: AppearanceUpdate | None = Field(
        default=None,
        json_schema_extra=_not_nullable_late,
        description="Changes the fields it holds; null is refused (clear fields individually).",
    )

    @field_validator("appearance", mode="before")
    @classmethod
    def _appearance_not_null(cls, v: object) -> object:
        if v is None:
            raise PydanticCustomError(
                "appearance_null", "clear fields individually (color: null, icon: null, tags: [])"
            )
        return v

    # end T2-M3


class TopicSummary(StrictModel):
    id: UUID
    slug: str
    name: str
    description: str
    status: TopicStatus
    current_version: int
    revision: int = Field(description="Bumped on every change to the topic's own fields.")
    question_count: int
    entry_count: int
    last_captured_at: datetime | None
    created_at: datetime
    updated_at: datetime
    archived_at: datetime | None
    schedule: Schedule | None
    schedule_updated_at: datetime | None = Field(
        description="When the schedule was last set or changed; due status ignores anything before it."
    )
    due: DueStatus | None = Field(description="Null when the topic has no schedule.")
    timer: Timer | None = Field(description="The current version's timer; null when the topic is not timed.")
    # T2-M4
    last_entry: EntryOut | None = Field(
        description="The latest counted entry, by (captured_at, id) descending; null when the topic has "
        "none. Derived like entry_count: a feed topic item is not re-sent when entries change."
    )
    # end T2-M4
    # T2-M3
    appearance: TopicAppearance = Field(description="Colour, emoji and tags; every key always present.")
    # end T2-M3


class TopicDetail(TopicSummary):
    questions: list[Question]


class TopicPage(StrictModel):
    items: list[TopicSummary]
    total: int
    limit: int
    offset: int


TopicSort = Literal[
    "due",
    "updated",
    "-updated",
    "name",
    "-name",
    "created",
    "-created",
    "activity",
    "-activity",
]
StatusFilter = Literal["active", "archived", "all"]


# ---------------------------------------------------------------------------
# Versions
# ---------------------------------------------------------------------------


class VersionDraft(StrictModel):
    questions: QuestionList
    base_version: StrictInt | None = Field(
        default=None,
        ge=1,
        description="Optional: the version this draft was based on. When given and stale, the dry run "
        "fails with 409 just as publishing would.",
    )
    timer: Timer | None = Field(
        default=None,
        description="Optional: the draft's timer (null for untimed). When given, a timer change with no "
        "question changes is a change, as publishing treats it; the report itself covers questions only.",
    )


class VersionCreate(VersionDraft):
    base_version: StrictInt = Field(
        ge=1,
        description="The version this edit was based on. Must equal the topic's current version "
        "(optimistic concurrency); otherwise 409.",
    )
    change_note: Annotated[str, Field(max_length=MAX_CHANGE_NOTE_LENGTH)] = ""
    timer: Timer | None = Field(
        description="The new version's timer, or null for an untimed topic. Required, so leaving it "
        "out can't switch timing off: send the current version's timer to keep it."
    )


class TopicVersionOut(StrictModel):
    version: int
    questions: list[Question]
    timer: Timer | None = Field(description="Null when this version is not timed.")
    change_note: str
    created_at: datetime
    entry_count: int


IssueLevel = Literal["error", "warning", "info"]
ChangeKind = Literal["added", "removed", "modified", "restored", "reordered"]


class CompatibilityIssue(StrictModel):
    level: IssueLevel
    question_key: str | None
    message: str


class QuestionChange(StrictModel):
    kind: ChangeKind
    question_key: str
    details: list[str] = []


class CompatibilityReport(StrictModel):
    ok: bool = Field(description="True when the draft can be published.")
    next_version: int
    issues: list[CompatibilityIssue]
    changes: list[QuestionChange]


# ---------------------------------------------------------------------------
# Entries & answers
# ---------------------------------------------------------------------------


class IntAnswer(StrictModel):
    key: str
    type: Literal["int"] = "int"
    value: int


class DoubleAnswer(StrictModel):
    key: str
    type: Literal["double"] = "double"
    value: float


class StrAnswer(StrictModel):
    key: str
    type: Literal["str"] = "str"
    value: str


class EnumAnswer(StrictModel):
    """Answer to a single-select enum question."""

    key: str
    type: Literal["enum"] = "enum"
    value: str


class EnumListAnswer(StrictModel):
    """Answer to a multi-select enum question (option values in option order)."""

    key: str
    type: Literal["enum_list"] = "enum_list"
    value: list[str]


AnswerOut = Annotated[
    IntAnswer | DoubleAnswer | StrAnswer | EnumAnswer | EnumListAnswer, Field(discriminator="type")
]

# The schema is spelled out: pydantic would emit ``patternProperties`` (from the key
# pattern), which code generators such as swift-openapi-generator drop. Validation is
# unchanged; ``number`` covers integers, so there is no separate integer branch.
AnswerMap = Annotated[
    dict[QuestionKey, AnswerValue | None],
    WithJsonSchema(
        {
            "type": "object",
            "propertyNames": {"pattern": KEY_PATTERN},
            "additionalProperties": {
                "anyOf": [
                    {"type": "number"},
                    {"type": "string"},
                    {"type": "array", "items": {"type": "string"}},
                    {"type": "null"},
                ]
            },
            "description": "Map of question key -> value. int questions take integers, double "
            "questions numbers, str questions strings, enum questions an option value, multi-select "
            "enum questions a list of option values. null/absent/empty list = unanswered.",
            "examples": [{"hours_slept": 7.5, "quality": "good", "factors": ["caffeine", "screen"]}],
        }
    ),
]


def check_captured_at(v: datetime | None, now: datetime | None = None) -> datetime | None:
    if v is None:
        return v
    if v < CAPTURED_AT_MIN:
        raise PydanticCustomError("captured_at_range", "must not be before 2000-01-01")
    now = now or datetime.now(UTC)
    if v > now + timedelta(hours=CAPTURED_AT_MAX_FUTURE_HOURS):
        raise PydanticCustomError(
            "captured_at_range", f"must not be more than {CAPTURED_AT_MAX_FUTURE_HOURS} hours in the future"
        )
    return v


CapturedAt = Annotated[
    AwareDatetime | None,
    AfterValidator(check_captured_at),
    Field(
        description="When the observation happened, in the client's clock (timezone-aware). May be "
        "in the past (offline/late submissions) but not more than 24h ahead or before 2000-01-01.",
    ),
]


class EntryCreate(StrictModel):
    id: UUID | None = Field(
        default=None,
        description="Client-generated id, for idempotent/offline-safe submission. Re-sending an entry "
        "with the same id for the same topic returns the existing entry (201) instead of a duplicate; "
        "the same id under another topic is a 409.",
    )
    answers: AnswerMap
    source: Source | None = Field(default=None, description="Defaults to the channel name.")
    captured_at: CapturedAt = None
    notes: Notes = ""
    meta: Meta = {}
    version: StrictInt | None = Field(
        default=None,
        ge=1,
        description="Topic version the answers were written against. Defaults to current.",
    )
    excluded: StrictBool | None = Field(
        default=None, description="Bad data (run-epic.md §1.4); null or absent: false."
    )


EditInstant = Annotated[
    AwareDatetime,
    AfterValidator(check_captured_at),
    Field(description="Stored truncated to whole milliseconds; the captured_at bounds apply."),
]


class TimingEditSegment(StrictModel):
    kind: Literal["step", "lap"]
    step: QuestionKey | None = Field(default=None, description="A step of the run's version; null for a lap.")
    ended_at: EditInstant = Field(description="Each segment starts where the previous one ended.")
    lap_type: QuestionKey | None = Field(
        default=None,
        description="A lap's type, a key of the run version's lap types (run-epic.md §1.2); null or "
        "absent: the type after the previous lap's. Not for a step.",
    )
    excluded: StrictBool = Field(default=False, description="The segment is bad data (run-epic.md §1.4).")


class TimingEditPause(StrictModel):
    start: EditInstant
    end: EditInstant


class TimingEdit(StrictModel):
    """A stopped run's times, replaced as a whole (timers.md §3.8). The server rebuilds the
    entry's ``Timing`` from it: the last segment's ``ended_at`` becomes the run's end and the
    entry's ``captured_at``."""

    started_at: EditInstant
    segments: Annotated[list[TimingEditSegment], Field(min_length=1, max_length=MAX_RUN_EVENTS)] = Field(
        description="In time order."
    )
    skipped: Annotated[list[QuestionKey], Field(max_length=MAX_STEPS)] = Field(
        description="Skipped step keys, in step order."
    )
    pauses: Annotated[list[TimingEditPause], Field(max_length=MAX_RUN_EVENTS)] = Field(
        description="Sorted, not overlapping, within the run."
    )


def _not_nullable(schema: dict[str, Any]) -> None:
    """Drop ``null`` from an optional field's schema: absent is allowed, ``null`` is refused."""
    schema.update(next(s for s in schema.pop("anyOf") if s.get("type") != "null"))


class EntryUpdate(StrictModel):
    """Partial update. ``answers`` merges into existing answers; a null value clears an answer."""

    answers: AnswerMap | None = None
    source: Source | None = None
    captured_at: CapturedAt = None
    notes: Notes | None = None
    meta: Meta | None = None
    expected_revision: ExpectedRevision = None
    excluded: StrictBool | None = Field(
        default=None, description="Bad data (run-epic.md §1.4); null or absent: unchanged."
    )
    # Optional but not nullable: an entry can't stop being timed (timers.md §3.8). The schema
    # leaves out `null`, and the before-validator refuses it.
    timing: TimingEdit | None = Field(
        default=None,
        json_schema_extra=_not_nullable,
        description="A timed entry's new run times (timers.md §3.8); requires expected_revision and "
        "excludes captured_at.",
    )

    @field_validator("timing", mode="before")
    @classmethod
    def _timing_not_null(cls, v: object) -> object:
        if v is None:
            raise PydanticCustomError("timing_null", "an entry's timing can't be removed")
        return v

    @model_validator(mode="after")
    def _timing_rules(self) -> Self:
        if "timing" not in self.model_fields_set:
            return self
        if self.captured_at is not None:
            raise field_error("captured_at", "not with timing: captured_at is the end of the edited timing")
        if self.expected_revision is None:
            raise field_error("expected_revision", "required with timing")
        return self


class TimingSegment(StrictModel):
    """One segment of a finished run: a named step's time, or a lap's (typed or not)."""

    kind: Literal["step", "lap"]
    step: str | None = Field(description="The step's key; null for a lap.")
    label: str = Field(description="The step's label in the run's version, or the lap's ('Lap n', 'Run 2').")
    started_at: datetime
    ended_at: datetime
    active_ms: int
    paused_ms: int = Field(description="Its overlap with the run's pauses.")
    lap_type: str | None = Field(
        default=None, description="The lap type's key (timers2.md §3.2); null for a step or an untyped lap."
    )
    event_id: UUID | None = Field(
        default=None,
        description="The next or lap event that opened the segment; null for the first segment (the start "
        "opened it), on a pre-v2 stored timing and after an edit (timers2.md §3.3).",
    )
    opened_by: Literal["start", "next", "lap", "skip"] | None = Field(
        default=None,
        description="The type of the event named by event_id ('start' for the first segment); null on a "
        "pre-v2 stored timing and after an edit.",
    )
    excluded: bool = Field(
        default=False,
        description="Bad data (run-epic.md §1.4): its time stays in the run's total and leaves every sum, "
        "average and target. Set by an exclude event, by an edit, or derived while an automatic stop "
        "that closed it is the run's terminal (§1.6).",
    )


class TimingMark(StrictModel):
    """A marked instant of a run (run-epic.md §1.3)."""

    id: UUID = Field(description="The mark event's id.")
    at: datetime = Field(description="The marked instant, after any move.")
    label: str | None = None
    kind: str = Field(description="Open: a client treats a kind it doesn't know as a plain 'mark'.")


class TimingPause(StrictModel):
    start: datetime
    end: datetime
    id: UUID | None = Field(
        default=None,
        description="The pause event's id (a gap pause carries its stop's id); null on a pre-v2 stored "
        "timing and after an edit.",
    )
    start_id: UUID | None = Field(
        default=None,
        description="The user pause event that began the pause; null when a gap began it, on a pre-v5 "
        "stored timing and after an edit (lap-move.md §3.2).",
    )
    end_id: UUID | None = Field(
        default=None,
        description="The user resume event that ended the pause; null when a gap resume or the stop "
        "ended it, on a pre-v5 stored timing and after an edit (lap-move.md §3.2).",
    )


class Timing(StrictModel):
    """A finished run's times (timers.md §2.3). Every instant is a whole millisecond;
    ``ended_at`` equals the entry's ``captured_at``."""

    started_at: datetime
    ended_at: datetime
    active_ms: int = Field(description="ended_at - started_at - paused_ms.")
    paused_ms: int
    complete: bool = Field(description="No steps, or every step has a segment and none was skipped.")
    edited: bool = Field(description="The times were edited after the run stopped.")
    segments: list[TimingSegment] = Field(description="In time order.")
    skipped: list[str] = Field(description="Skipped step keys, in step order.")
    pauses: list[TimingPause]
    terminal_id: UUID | None = Field(
        default=None,
        description="The applied stop that closed the run (a reopen names it); null on a pre-v2 stored "
        "timing. Kept by an edit.",
    )
    marks: list[TimingMark] = Field(
        default_factory=list, description="By instant then id (run-epic.md §1.3)."
    )
    auto_ended: bool = Field(
        default=False,
        description="The terminal stop is an automatic end (run-epic.md §1.6): the client offers Carry on.",
    )


class EntryOut(StrictModel):
    id: UUID
    topic_id: UUID
    version: int
    revision: int = Field(description="Bumped on every update.")
    source: str
    channel: Channel
    captured_at: datetime
    created_at: datetime
    updated_at: datetime
    notes: str
    meta: dict[str, str]
    answers: list[AnswerOut]
    timing: Timing | None = Field(description="A finished run's times; null for an untimed entry.")
    excluded: bool = Field(
        default=False,
        description="Bad data (run-epic.md §1.4): listed and counted, left out of every aggregate.",
    )


class EntryPage(StrictModel):
    items: list[EntryOut]
    total: int
    limit: int
    offset: int


EntryOrder = Literal["captured_at", "-captured_at", "created_at", "-created_at"]


# ---------------------------------------------------------------------------
# Aggregation
# ---------------------------------------------------------------------------


class HistogramBin(StrictModel):
    lower: float
    upper: float
    count: int


class NumericStats(StrictModel):
    key: str
    label: str
    type: Literal["int", "double"]
    count: int
    missing: int
    min: float | None
    max: float | None
    mean: float | None
    median: float | None
    stddev: float | None
    sum: float | None
    histogram: list[HistogramBin]


class ValueCount(StrictModel):
    value: str
    count: int


class RecentText(StrictModel):
    entry_id: UUID
    value: str
    captured_at: datetime


class StrStats(StrictModel):
    key: str
    label: str
    type: Literal["str"]
    count: int
    missing: int
    distinct: int
    top: list[ValueCount]
    recent: list[RecentText]


class EnumOptionCount(StrictModel):
    value: str
    label: str
    archived: bool
    count: int = Field(description="Answered entries that selected this option.")
    share: float = Field(
        description="count / answered entries (0-1). Multi-select shares can sum to more than 1."
    )


class EnumStats(StrictModel):
    key: str
    label: str
    type: Literal["enum"]
    multiple: bool = Field(description="Whether the question (as currently configured) is multi-select.")
    count: int
    missing: int
    options: list[EnumOptionCount]


QuestionStats = Annotated[NumericStats | StrStats | EnumStats, Field(discriminator="type")]


class TopicStats(StrictModel):
    topic_id: UUID
    entry_count: int
    first_captured_at: datetime | None
    last_captured_at: datetime | None
    sources: list[ValueCount]
    questions: list[QuestionStats] = Field(
        description="One entry per question in the current version plus any historic questions with data."
    )


Bucket = Literal["day", "week", "month"]


class SeriesPoint(StrictModel):
    start: datetime
    count: int
    mean: float | None = None
    min: float | None = None
    max: float | None = None
    option_counts: dict[str, int] = Field(
        default={}, description="Enum questions: entries in the bucket that selected each option."
    )


class QuestionSeries(StrictModel):
    key: str
    type: Literal["int", "double", "str", "enum"]
    bucket: Bucket
    points: list[SeriesPoint]


class TimingSummary(StrictModel):
    """Best, median and mean of active times in milliseconds; null when there are none."""

    best_ms: int | None
    median_ms: int | None
    mean_ms: int | None


class TimingStepStats(StrictModel):
    key: str
    label: str = Field(description="The latest version's label for the key, else its latest segment's.")
    current: bool = Field(description="The key is a step of the current version.")
    done: int = Field(description="Runs with a segment for the step.")
    skipped: int = Field(description="Runs that skipped the step.")
    best_ms: int | None = Field(description="Over the done segments' active_ms, from every run.")
    median_ms: int | None
    mean_ms: int | None


# T2-M1: timers2.md §7.4
class TimingLapTypeStats(StrictModel):
    key: str
    label: str = Field(description="The latest version's label for the lap type.")
    laps: int = Field(description="Lap segments of this type, over every timed run.")
    best_ms: int | None = Field(description="Over those segments' active_ms.")
    median_ms: int | None
    mean_ms: int | None
    target_ms: int | None = Field(
        default=None, description="The current version's target for the type (run-epic.md §1.7)."
    )
    runs_met: int = Field(
        default=0,
        description="Non-excluded runs in range whose summed time of the type reached the target of "
        "their own version.",
    )


# end T2-M1


class TimingLaps(StrictModel):
    runs_with_laps: int
    median_ms: int | None = Field(description="Of each such run's summed lap time.")
    mean_ms: int | None


class TimingPaused(StrictModel):
    runs_with_pauses: int = Field(description="Runs with paused_ms > 0.")
    median_ms: int | None


class TimingSeriesPoint(StrictModel):
    entry_id: UUID
    captured_at: datetime = Field(description="The run's end.")
    started_at: datetime
    active_ms: int
    paused_ms: int
    complete: bool
    steps: dict[str, int] = Field(description="Each step segment's key and its active_ms.")
    lap_types: dict[str, int] = Field(
        description="Each lap type and its lap segments' summed active_ms; untyped laps are left out."
    )  # T2-M1: timers2.md §7.4
    excluded: bool = Field(default=False, description="The entry is bad data (run-epic.md §1.4).")
    counted_ms: int = Field(
        default=0, description="active_ms less the excluded segments' active time (run-epic.md §1.4)."
    )
    cycles: int = Field(default=0, description="The run's cycles (run-epic.md §1.6).")


class TopicTiming(StrictModel):
    """Timing stats over the timed entries in range (timers.md §9). Durations are active
    time in integer milliseconds; untimed entries count toward nothing here."""

    runs: int
    excluded_runs: int = Field(
        default=0, description="How many of `runs` are bad data (run-epic.md §1.4); they feed no summary."
    )
    complete_runs: int
    total: TimingSummary = Field(description="Best, median and mean run totals, over complete runs only.")
    steps: list[TimingStepStats] = Field(
        description="Every step key seen in range: the current version's steps in step order, "
        "then the rest by key."
    )
    lap_types: list[TimingLapTypeStats] = Field(
        description="Every lap type with a lap segment in range: the current version's lap types in order, "
        "then the rest by key. Keyed apart from steps; untyped laps count only toward laps."
    )  # T2-M1: timers2.md §7.4
    laps: TimingLaps
    paused: TimingPaused
    series: list[TimingSeriesPoint] = Field(
        description="One point per timed entry, by captured_at then entry_id."
    )


class EntryFilters(StrictModel):
    captured_from: AwareDatetime | None = None
    captured_to: AwareDatetime | None = None
    version: int | None = None
    source: str | None = None
    channel: Channel | None = None
    excluded: bool | None = Field(default=None, description="Bad data only, or none of it; null: both.")


# ---------------------------------------------------------------------------
# Meta
# ---------------------------------------------------------------------------


class QuestionTypeInfo(StrictModel):
    type: Literal["int", "double", "str", "enum"]
    description: str
    json_schema: dict[str, object]


class Limits(StrictModel):
    """Validation ceilings, so clients can mirror server-side validation without hard-coding."""

    key_pattern: str = KEY_PATTERN
    slug_pattern: str = SLUG_PATTERN
    time_pattern: str = TIME_PATTERN
    max_questions: int = MAX_QUESTIONS
    max_enum_options: int = MAX_ENUM_OPTIONS
    max_str_length: int = MAX_STR_LENGTH
    max_label_length: int = MAX_LABEL_LENGTH
    max_help_text_length: int = MAX_HELP_TEXT_LENGTH
    max_unit_length: int = MAX_UNIT_LENGTH
    max_decimals: int = MAX_DECIMALS
    max_topic_name_length: int = MAX_TOPIC_NAME_LENGTH
    max_description_length: int = MAX_DESCRIPTION_LENGTH
    max_change_note_length: int = MAX_CHANGE_NOTE_LENGTH
    max_source_length: int = MAX_SOURCE_LENGTH
    max_notes_length: int = MAX_NOTES_LENGTH
    max_meta_entries: int = MAX_META_ENTRIES
    max_meta_key_length: int = MAX_META_KEY_LENGTH
    max_meta_value_length: int = MAX_META_VALUE_LENGTH
    captured_at_min: datetime = CAPTURED_AT_MIN
    captured_at_max_future_hours: int = CAPTURED_AT_MAX_FUTURE_HOURS
    schedule_max_times: int = SCHEDULE_MAX_TIMES
    interval_min_minutes: int = INTERVAL_MIN_MINUTES
    interval_max_minutes: int = INTERVAL_MAX_MINUTES
    # T2-M1: Timer v2 (docs/specs/timers2.md §1.2)
    max_steps: int = MAX_STEPS
    max_lap_types: int = MAX_LAP_TYPES
    max_variables: int = MAX_VARIABLES
    max_alerts: int = MAX_ALERTS
    max_expr_length: int = MAX_EXPR_LENGTH
    max_var_name_length: int = MAX_VAR_NAME_LENGTH
    max_short_label_length: int = MAX_SHORT_LABEL_LENGTH
    # end T2-M1
    # T2-M3: topic appearance (docs/specs/appearance.md §1.3)
    max_tags: int = MAX_TAGS
    max_tag_length: int = MAX_TAG_LENGTH
    max_icon_length: int = MAX_ICON_LENGTH
    color_names: list[ColorName] = Field(
        default_factory=lambda: list(COLOR_NAMES), description="The palette's names, in palette order."
    )
    # end T2-M3


# ---------------------------------------------------------------------------
# Push notifications
# ---------------------------------------------------------------------------


def _check_endpoint(v: str) -> str:
    try:
        check_endpoint(v)
    except PushEndpointRejected as exc:
        raise PydanticCustomError("push_endpoint", str(exc).replace("{", "{{").replace("}", "}}")) from None
    return v


PushEndpoint = Annotated[
    str, Field(min_length=1, max_length=MAX_PUSH_ENDPOINT_LENGTH), AfterValidator(_check_endpoint)
]
PushKey = Annotated[str, Field(min_length=1, max_length=MAX_PUSH_KEY_LENGTH)]


class PushConfig(StrictModel):
    public_key: str = Field(
        description="VAPID public key (base64url, uncompressed P-256 point): the applicationServerKey "
        "for PushManager.subscribe()."
    )
    apns_enabled: bool = Field(
        description="Whether this server can send APNs notifications (to the iOS app). When false, "
        "devices can still register, but nothing is sent to them."
    )


class PushKeys(StrictModel):
    p256dh: PushKey
    auth: PushKey


class PushSubscriptionIn(StrictModel):
    """A browser PushSubscription (``subscription.toJSON()``), upserted by endpoint."""

    endpoint: PushEndpoint
    keys: PushKeys
    user_agent: Annotated[str | None, Field(max_length=MAX_USER_AGENT_LENGTH)] = None

    @field_validator("user_agent")
    @classmethod
    def _blank_is_none(cls, v: str | None) -> str | None:
        return v or None


class PushSubscriptionOut(StrictModel):
    id: UUID
    endpoint: str
    created_at: datetime


class PushSubscriptionDelete(StrictModel):
    endpoint: Annotated[str, Field(min_length=1, max_length=MAX_PUSH_ENDPOINT_LENGTH)]


class PushTestResult(StrictModel):
    sent: int
    failed: int


class QuickLogOption(StrictModel):
    value: str
    label: str


class QuickLogEnum(StrictModel):
    """A single-select enum a notification can log: the options it offers as actions.

    With 1-4 active options, all of them, in question order. With 5-6, the 3 most-used
    (most-used first, ties in question order), and a "More…" action opens the record
    screen (docs/ios/specs/notifications.md §2.3).
    """

    type: Literal["enum"] = "enum"
    key: str
    label: str
    options: list[QuickLogOption]
    total_options: int  # the number of active options


class QuickLogNumber(StrictModel):
    """An int or double question a notification can log, with its latest valid value."""

    type: Literal["int", "double"]
    key: str
    label: str
    unit: str | None
    min: int | float | None
    max: int | float | None
    decimals: int | None
    last_value: int | float | None


class QuickLogSingle(StrictModel):
    """A topic with no questions (a "single" topic): its reminder logs it with one action,
    "Log it", an entry with no answers (docs/ios/specs/notifications.md §4.1).
    """

    type: Literal["single"] = "single"


class QuickLogTimed(StrictModel):
    """A timed topic: its reminder starts a run with one action, "Start" (docs/specs/timers.md
    §10.1). Its questions are answered at Stop, so none is offered here.
    """

    type: Literal["timed"] = "timed"


type QuickLogDescriptor = QuickLogEnum | QuickLogNumber | QuickLogSingle | QuickLogTimed


class PushPayload(StrictModel):
    """JSON body of every Web Push message (consumed by the service worker).

    The first five fields are the original contract. The rest carry the actionable
    fields, with the same shapes as the APNs payload's ``quickr`` dict (null on a test
    push); older service workers ignore them.
    """

    title: str
    body: str
    url: str
    tag: str
    topic_slug: str | None = None
    v: int = 1
    kind: Literal["due", "test"] = "due"
    server_id: str | None = None
    topic_id: str | None = None
    version: int | None = None
    due_since: str | None = None  # canonical: UTC, whole seconds, "Z"
    quick_log: QuickLogEnum | QuickLogNumber | QuickLogSingle | QuickLogTimed | None = None


ApnsToken = Annotated[
    str,
    Field(pattern=APNS_TOKEN_PATTERN, description="The APNs device token, hex (stored lower-case)."),
    AfterValidator(str.lower),
]
ApnsEnvironment = Literal["sandbox", "production"]


class ApnsDeviceIn(StrictModel):
    """An iOS app install's APNs registration, upserted by token (sent on every launch)."""

    token: ApnsToken
    environment: ApnsEnvironment = Field(
        description="The APNs host the token belongs to: sandbox for debug builds, production for "
        "TestFlight and App Store builds."
    )
    bundle_id: Annotated[str | None, Field(pattern=BUNDLE_ID_PATTERN)] = None
    app_version: Annotated[str | None, Field(max_length=MAX_APP_VERSION_LENGTH)] = None
    device_name: Annotated[str | None, Field(max_length=MAX_DEVICE_NAME_LENGTH)] = None

    @field_validator("app_version", "device_name")
    @classmethod
    def _blank_is_none(cls, v: str | None) -> str | None:
        return v or None


class ApnsDeviceOut(StrictModel):
    id: UUID
    token: str
    environment: ApnsEnvironment
    bundle_id: str | None
    app_version: str | None
    device_name: str | None
    created_at: datetime
    updated_at: datetime


class ApnsDeviceRef(StrictModel):
    """One device, by token (unregister, test)."""

    token: ApnsToken


LiveActivityPushToken = Annotated[
    str,
    Field(
        pattern=LIVE_ACTIVITY_TOKEN_PATTERN, description="A Live Activity push token, hex (stored lowercase)."
    ),
    AfterValidator(str.lower),
]
LiveActivityTokenKind = Literal["start", "update"]


class LiveActivityIn(StrictModel):
    """A Live Activity push token (timers.md §10.3), upserted by token: the device's push-to-start
    token, or one activity's update token with the topic and run it shows."""

    token: LiveActivityPushToken
    kind: LiveActivityTokenKind = Field(
        description="start: the device's push-to-start token (it replaces the device's older ones). "
        "update: one activity's update token."
    )
    device_token: ApnsToken = Field(description="The APNs device token of the phone that owns it.")
    environment: ApnsEnvironment
    topic_id: UUID | None = Field(default=None, description="update (required): the activity's topic.")
    run_id: UUID | None = Field(default=None, description="update (required): the run it was started for.")

    @model_validator(mode="after")
    def _fields_for_kind(self) -> Self:
        for name in ("topic_id", "run_id"):
            if self.kind == "update" and getattr(self, name) is None:
                raise field_error(name, "required for an update token")
            if self.kind == "start" and getattr(self, name) is not None:
                raise field_error(name, "a push-to-start token has no topic or run")
        return self


class LiveActivityOut(StrictModel):
    token: str
    kind: LiveActivityTokenKind
    device_token: str
    environment: ApnsEnvironment
    topic_id: UUID | None
    run_id: UUID | None
    created_at: datetime


class LiveActivityRef(StrictModel):
    """One Live Activity token, by token (unregister)."""

    token: LiveActivityPushToken


# ---------------------------------------------------------------------------
# Client versions (docs/specs/client-versions.md §3)
# ---------------------------------------------------------------------------


class ClientLevels(StrictModel):
    ios: int
    web: int


class UpdateUrls(StrictModel):
    ios: str = Field(description="Where the iOS app sends the user to update (default: TestFlight).")


class ClientVersions(StrictModel):
    """The API level this server speaks, and the lowest client level it accepts per platform."""

    api_level: int
    min_client_level: ClientLevels
    update_url: UpdateUrls


class ClientOutdatedProblem(Problem):
    """426 ``client_outdated``: the client's level is below the server's minimum for its platform.
    Nothing was done; the client keeps its unsent data and asks the user to update."""

    min_client_level: int
    client_level: int


# ---------------------------------------------------------------------------
# Runs (docs/specs/timers.md §3)
# ---------------------------------------------------------------------------

RunEventKind = Literal[
    "start",
    "next",
    "lap",
    "skip",
    "pause",
    "resume",
    "stop",
    "finish",
    "discard",
    # T2-M1: timers2.md §7.1
    "reopen",
    "remove",
    # lap-move.md §3.2 (api_level 3)
    "move",
    # run-epic.md §1.3, §1.4 (api_level 4)
    "mark",
    "exclude",
]
ReopenGap = Literal["pause", "active"]
RunStatusName = Literal["running", "paused", "finishing", "stopped", "discarded"]
VoidReason = Literal[
    "merged",
    "already_closed",
    "run_edited",
    "entry_deleted",
    "before_start",
    "after_stop",
    "too_long",
    "stale",
    "no_step",
    "already_paused",
    "not_paused",
    # T2-M1: timers2.md §3.3
    "reverted",
    "not_stopped",
    "deleted",
    "no_target",
    # lap-move.md §3.2: a move whose `to` is outside its window
    "out_of_range",
]
RunListStatus = Literal["open", "finishing"]

# Which optional fields each event type needs (timers.md §3.2).
_REQUIRED_FOR: dict[str, tuple[str, ...]] = {
    "start": ("topic_id", "version"),
    "next": ("seg",),
    "lap": ("seg",),
    "skip": ("seg", "step"),
    "resume": ("pause_id",),
    "remove": ("target",),  # T2-M1: a reopen's target may be null (timers2.md §4.2)
    "move": ("target", "to"),  # lap-move.md §3.2
    "exclude": ("target", "excluded"),  # run-epic.md §1.4
}
_TARGETED = frozenset({"reopen", "remove", "move", "exclude"})
# The one event type each of these fields belongs to (run-epic.md §1.1): on another type it is 422.
_ONLY_FOR: dict[str, tuple[str, ...]] = {
    "lap_type": ("lap",),
    "label": ("mark",),
    "kind": ("mark",),
    "excluded": ("exclude",),
    "gap": ("reopen",),
}


class RunDevice(StrictModel):
    """The iOS device that sent the event, for Live Activity pushes (timers.md §10.3)."""

    apns_token: ApnsToken
    live_activity: StrictBool


class RunEventIn(StrictModel):
    """One tap on a run (``recordRunEvent``). Idempotent by ``id``."""

    id: UUID = Field(description="The event id, client-generated. For a start it must equal the run id.")
    type: RunEventKind
    at: Annotated[
        AwareDatetime,
        AfterValidator(check_captured_at),
        Field(
            description="The tap, on the server's clock as the device estimates it (X-QuickR-Server-Time). "
            "Stored truncated to whole milliseconds. Not before 2000-01-01, at most 24h ahead; a start's "
            "at most 7 days old."
        ),
    ]
    seg: Annotated[StrictInt, Field(ge=0)] | None = Field(
        default=None, description="next, lap and skip (required): the open segment the device saw."
    )
    step: QuestionKey | None = Field(
        default=None, description="skip (required): the step the device saw as being skipped."
    )
    pause_id: UUID | None = Field(default=None, description="resume (required): the pause event it ends.")
    # T2-M1: timers2.md §4.2, §7.1
    target: UUID | None = Field(
        default=None,
        description="reopen, remove, move and exclude only: the event acted on. remove (required): a "
        "pause, a lap, a mark, or a reopened stop. reopen: the run's terminal stop; null means the current "
        "terminal, which the server resolves and stores. move (required): the next, lap, pause, resume or "
        "mark whose instant it changes, or the run's start event or its terminal stop (run-epic.md "
        "§1.5). exclude (required): the event that opened the segment, a lap or a next, or the start "
        "event for the first segment.",
    )
    # lap-move.md §3.2
    to: Annotated[AwareDatetime, AfterValidator(check_captured_at)] | None = Field(
        default=None,
        description="move only (required): the target's new instant. Stored truncated to whole "
        "milliseconds. Not before 2000-01-01, at most 24h ahead.",
    )
    # run-epic.md §1.1 (api_level 4)
    lap_type: QuestionKey | None = Field(
        default=None,
        description="lap only: the lap type this lap opens, a key of the run version's lap types; null "
        "or absent: the type after the previous lap's (run-epic.md §1.2).",
    )
    label: ShortLabel | None = Field(default=None, description="mark only: its label.")
    kind: Annotated[str, Field(min_length=1, max_length=MAX_SHORT_LABEL_LENGTH)] | None = Field(
        default=None, description="mark only: an open string; 'mark' when absent (run-epic.md §1.3)."
    )
    excluded: StrictBool | None = Field(
        default=None, description="exclude only (required): the target's segment is, or isn't, bad data."
    )
    gap: ReopenGap | None = Field(
        default=None,
        description="reopen only: 'pause' (or absent), the time since the stop becomes a pause; 'active', "
        "the stop is undone whole and that time is active time of the lap it closed (run-epic.md §1.6).",
    )
    topic_id: UUID | None = Field(default=None, description="start (required): the timed topic.")
    version: Annotated[StrictInt, Field(ge=1)] | None = Field(
        default=None, description="start (required): the topic version the run is pinned to."
    )
    answers: AnswerMap | None = Field(default=None, description="stop and finish only.")
    notes: Notes | None = Field(default=None, description="stop and finish only.")
    meta: Meta | None = None
    source: Source | None = Field(default=None, description="Defaults to the channel name.")
    device: RunDevice | None = None

    @model_validator(mode="after")
    def _fields_for_type(self) -> Self:
        for name in _REQUIRED_FOR.get(self.type, ()):
            if getattr(self, name) is None:
                raise field_error(name, f"required for a {self.type} event")
        if self.type not in ("stop", "finish"):
            for name in ("answers", "notes"):
                if getattr(self, name) is not None:
                    raise field_error(name, "only a stop or a finish carries answers and notes")
        if self.type not in _TARGETED and self.target is not None:
            raise field_error("target", "only a reopen, a remove, a move or an exclude names a target")
        for name, types in _ONLY_FOR.items():
            if self.type not in types and getattr(self, name) is not None:
                raise field_error(name, f"only a {types[0]} carries `{name}`")
        if self.type != "move" and self.to is not None:
            raise field_error("to", "only a move carries `to`")
        return self


class RunEventOut(StrictModel):
    id: UUID
    type: RunEventKind
    at: datetime
    seg: int | None
    step: str | None
    pause_id: UUID | None
    target: UUID | None = Field(
        description="A reopen's, remove's or move's target as stored: a reopen sent without one carries "
        "the stop the server resolved it to (timers2.md §4.2); null for other types."
    )  # T2-M1
    to: datetime | None = Field(
        default=None,
        description="A move's new instant for its target (lap-move.md §3.2); null for other types.",
    )
    lap_type: str | None = Field(default=None, description="A lap's named type; null for other types.")
    label: str | None = Field(default=None, description="A mark's label; null for other types.")
    kind: str | None = Field(default=None, description="A mark's kind as sent; null for other types.")
    excluded: bool | None = Field(default=None, description="An exclude's flag; null for other types.")
    gap: ReopenGap | None = Field(default=None, description="A reopen's gap as sent; null for other types.")
    auto: bool | None = Field(
        default=None,
        description="true on a stop the server made: an automatic end (run-epic.md §1.6). Output only: a "
        "client can't send it.",
    )
    arrival: int = Field(description="Server arrival order.")
    effect: Literal["applied", "void"]
    reason: VoidReason | None
    source: str


class RunEventEffect(StrictModel):
    effect: Literal["applied", "void"]
    reason: VoidReason | None


class RunOpenSegment(StrictModel):
    index: int = Field(description="The `seg` a next, lap or skip of this segment sends.")
    kind: Literal["step", "lap"]
    step: str | None
    label: str
    started_at: datetime
    lap_type: str | None = Field(
        default=None, description="The lap type's key; null for a step or an untyped lap."
    )
    excluded: bool = Field(default=False, description="Bad data (run-epic.md §1.4).")
    event_id: UUID | None = Field(
        default=None, description="Its opener, as TimingSegment.event_id; null for the start's segment."
    )
    opened_by: Literal["start", "next", "lap", "skip"] | None = Field(
        default=None, description="As TimingSegment.opened_by."
    )


class RunState(StrictModel):
    """The fold's output (timers.md §4.3). For a stopped run, ``segments``, ``skipped`` and
    ``pauses`` are exactly its entry's ``timing``, until the times are edited: an edited run
    (``RunOut.edited``) keeps its last fold, and its entry holds the edited times."""

    status: RunStatusName
    started_at: datetime
    ended_at: datetime | None
    open: RunOpenSegment | None = Field(description="The segment being timed; null once the run closes.")
    next_step: str | None = Field(description="The step Next starts; null when it would start a lap.")
    paused_since: datetime | None
    segments: list[TimingSegment] = Field(description="Closed so far, in time order.")
    skipped: list[str]
    pauses: list[TimingPause] = Field(description="Ended pauses; an open one is paused_since.")
    effects: dict[str, RunEventEffect] = Field(description="Each event's effect, by lowercase event id.")
    terminal_id: UUID | None = Field(
        default=None,
        description="The applied stop that closed the run; null while open, after a reopen and for a "
        "discarded run (timers2.md §3.3).",
    )
    next_lap_type: str | None = Field(
        default=None,
        description="The type of the lap a `lap` tap would open now; null when untyped or the run is closed.",
    )
    lap_count: int = Field(default=0, description="Closed lap segments.")
    marks: list[TimingMark] = Field(default_factory=list, description="Applied marks, by instant then id.")
    last_activity_at: datetime | None = Field(
        default=None,
        description="The latest instant something happened in an open run: the open segment's start, the "
        "last resume, or the last applied reopen (run-epic.md §1.6). null once the run is closed, and on "
        "a state stored before fold v6.",
    )

    @model_validator(mode="before")
    @classmethod
    def _lap_count_before_fold_v4(cls, data: Any) -> Any:
        """A state stored before fold v4 has no ``lap_count``: count its closed lap segments."""
        if isinstance(data, dict) and data.get("lap_count") is None:
            segments = data.get("segments") or []
            laps = sum(1 for s in segments if isinstance(s, dict) and s.get("kind") == "lap")
            data = {**data, "lap_count": laps}
        return data


class RunOut(StrictModel):
    """A run in any status, with every event and its current effect."""

    id: UUID
    topic_id: UUID
    version: int
    status: RunStatusName
    revision: int = Field(description="Bumped by every event and status change.")
    started_at: datetime
    ended_at: datetime | None = Field(description="The stop's at; null until the run stops.")
    edited: bool = Field(description="The entry's times were edited; later events are void.")
    events: list[RunEventOut] = Field(description="In arrival order.")
    state: RunState
    aliases: list[UUID] = Field(description="Run ids merged into this one.")


class RunEventResultEvent(StrictModel):
    id: UUID
    effect: Literal["applied", "void"]
    reason: VoidReason | None


class RunEventResult(StrictModel):
    event: RunEventResultEvent
    run: RunOut = Field(description="The target run: not the path's id when that is an alias.")
    entry: EntryOut | None = Field(description="The run's entry, once it is stopped and the entry exists.")


# ---------------------------------------------------------------------------
# Change feed
# ---------------------------------------------------------------------------


class FeedEntry(StrictModel):
    kind: Literal["entry"] = "entry"
    seq: int
    entry: EntryOut


class FeedTopic(StrictModel):
    """A topic's current state. Its derived fields (``entry_count``, ``last_captured_at``,
    ``due``, ``last_entry``) are not re-sent when entries change: clients recompute them from entries."""

    kind: Literal["topic"] = "topic"
    seq: int
    topic: TopicDetail


class FeedVersion(StrictModel):
    """A published question version (immutable; ``version.entry_count`` is as of this page)."""

    kind: Literal["version"] = "version"
    seq: int
    id: UUID
    topic_id: UUID
    version: TopicVersionOut


class FeedRun(StrictModel):
    """A run that is open or finishing in the page's snapshot (timers.md §7.1). A closed run
    leaves the feed as a ``run`` deletion; a stopped run's data arrives as its entry."""

    kind: Literal["run"] = "run"
    seq: int
    run: RunOut


FeedItem = Annotated[FeedEntry | FeedTopic | FeedVersion | FeedRun, Field(discriminator="kind")]


DeletionKind = Literal["entry", "topic", "version", "run"]


class FeedDeletion(StrictModel):
    """A permanently deleted id. A topic deletion also deletes all of its versions, entries and
    runs. A ``run`` deletion means the run is closed, no longer open or finishing: it stopped,
    was discarded, or went with its topic. A stopped run may be reopened, so a later ``run`` item
    with a higher ``revision`` can follow its deletion (timers2.md §5.1, §5.2)."""

    kind: DeletionKind
    seq: int
    id: UUID
    topic_id: UUID
    deleted_at: datetime
    revision: int | None = Field(
        description="A run deletion: the run's revision in the page's snapshot, which bounds every "
        "earlier state of the run. Null for a run that went with its topic and for other kinds "
        "(timers2.md §5.2)."
    )  # T2-M1


class ChangesPage(StrictModel):
    """One page of the change feed, read from a single consistent snapshot.

    Each changed entity appears once, in its latest state (``items``) or as a deletion
    (``deleted``). Apply ``items`` in order (topics, then versions, then entries, then runs),
    then ``deleted`` (runs, then entries, then versions, then topics), then store ``next`` as
    the cursor.
    """

    items: list[FeedItem]
    deleted: list[FeedDeletion]
    next: int = Field(description="Cursor for the next page: the highest seq in this page.")
    has_more: bool
    head: int = Field(
        description="The server's highest seq. A client cursor above it means the database was "
        "restored or reset: treat it like an epoch change."
    )
    epoch: str = Field(
        description="Changes when the database is restored or reset. On a mismatch, rebuild from after=0."
    )
    server_id: str = Field(description="Stable random id of this server (one local store per server).")
    server_time: datetime
