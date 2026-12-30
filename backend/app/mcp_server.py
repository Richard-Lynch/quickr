"""FastMCP server exposing the same service layer as the HTTP API.

Tools return the same Pydantic models as the REST API, so MCP clients get the
identical, fully typed output schemas.
"""

from __future__ import annotations

from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from datetime import timedelta
from typing import Annotated, Any, Literal
from uuid import UUID, uuid4

import mcp_types as mt
from fastmcp import FastMCP
from fastmcp.exceptions import ToolError
from fastmcp.server.middleware import CallNext, Middleware, MiddlewareContext
from fastmcp.tools import ToolResult
from fastmcp.utilities.types import Image
from pydantic import AwareDatetime, Field, ValidationError
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_sessionmaker
from app.errors import DomainError, InvalidRequest
from app.models import Channel
from app.schemas.api import (
    AnswerMap,
    Bucket,
    CompatibilityReport,
    EntryCreate,
    EntryFilters,
    EntryOut,
    EntryPage,
    EntryUpdate,
    Meta,
    QuestionList,
    QuestionSeries,
    ReopenGap,
    RunEventIn,
    RunEventResult,
    RunListStatus,
    RunOut,
    Schedule,
    StatusFilter,
    TimingEdit,
    TopicCreate,
    TopicDetail,
    TopicPage,
    TopicSort,
    TopicStats,
    TopicUpdate,
    TopicVersionOut,
    VersionCreate,
)
from app.schemas.base import describe_issues, issues_from
from app.schemas.feedback import (
    FeedbackInclude,
    FeedbackKind,
    FeedbackOut,
    FeedbackPage,
    FeedbackSourceName,
    FeedbackStatus,
    FeedbackUpdate,
    expand_include,
)
from app.schemas.questions import QuestionKey, ShortLabel, Timer
from app.services import entries as entry_svc
from app.services import run_backdate
from app.services import runs as run_svc
from app.services import stats as stats_svc
from app.services import topics as topic_svc
from app.services.appearance import COLOR_NAMES, ColorName
from app.services.feedback import queries as feedback_svc

INSTRUCTIONS = """\
trackR records structured answers ("entries") against config-driven "topics".
An entry is one set of answers for a topic. A topic has an ordered list of
questions; each question has a stable `key` and a `type` of int | double | str |
enum with constraints (min/max, length, options). Enum questions with
`multiple: true` take a list of option values.

Typical flow: `list_topics` (or `get_topic` by slug) to discover the question
keys and constraints, then `record_entry` with `answers` as {key: value}.
Topics may have a `schedule` (daily times or an interval); `due` tells you
whether an entry is expected now, and `list_due_topics` lists the ones waiting.
To change questions, call `check_topic_version` with the full new question list,
then `publish_topic_version` with `base_version` = the topic's current_version.
Question types can never change for a key and enum options can only be archived.
A topic is timed when its current version has a `timer`:
`{steps: [{key, label, alerts}], laps: [{key, label, alerts}], variables: [{name, ms}]}`.
No steps is a plain stopwatch. `laps` names lap types: one renames laps ("Cig 1, Cig 2"),
two or more cycle ("Run 1, Rest 1, Run 2"). An alert fires when a step's or lap's active
time reaches `at`, an expression over the variables (`t/2`, `t+30s`); the server fills
`at_ms`. `publish_topic_version` requires `timer`: pass the current version's (from
`list_topic_versions`) to keep it, or null for untimed.
With two or more lap types a run has cycles: a cycle starts at each lap of the first type.
A timer's `run_noun` renames "run" for the topic ("Bowl"), and a lap type's `target_ms` is
the target for that type's counted time in one run. `auto_end_ms` ends a run left on one
stage that long with no tap (never while paused): the server stores the stop, backdated,
with `auto` true, and flags the stuck lap as bad data while that stop stands.

Timing: `start_run`, then `run_action` for each tap (next, lap, skip, pause, resume, stop),
acting on what is open now. A lap may name its lap type (`lap_type`); without one the
types rotate. A lap, next or pause may carry an earlier `at` ("I forgot to
lap 30 s ago"), after the run's last boundary of that kind; a time that would change an
existing tap is refused. A stop makes the entry, or leaves the run `finishing` when
required questions are unanswered: `run_action` finish with the answers then makes it. A
stopped run can be resumed with `run_action` reopen (the gap becomes a pause; with `gap`
"active", meant for a run that ended automatically, the open lap carries on from its own
start and the gap is its time); `run_action`
remove with the id of a pause, lap or mark event deletes it (a lap merges into the previous
segment); discard after a reopen reverts it. `run_action` move with a lap, next, pause or
resume event id and `to` retimes that boundary between its neighbours; labels don't change;
a move into or across a stopped gap is void `out_of_range`. A move may also target the
run's start (the run id), its terminal stop or a mark; the run stays within 7 days.
`run_action` mark adds a time marker at `at`, with an optional `label`.
`list_runs` shows open and finishing runs;
`get_run` any run. A stopped run's times can also be replaced with `edit_run_timing` on its
entry (same id as the run), after which late taps are ignored. `update_entry` can't change
a timed entry's captured_at. `record_entry` on a timed topic records an untimed entry.

Bad data: `excluded` on `record_entry` and `update_entry` flags an entry, and `run_action`
exclude flags one lap or step of a run (`target`: the lap or next event that opened it, or
the run id for the first one; `excluded` true or false). Flagged entries and laps are still
listed and counted (entries, runs, the run's own total), and are left out of every average,
sum, summary and target. `list_entries` with `excluded` true or false lists only bad data,
or none of it.

A topic's `appearance` is a colour, one emoji and tags: set them with `color`, `icon`
and `tags` on `create_topic`/`update_topic` (`clear_color`/`clear_icon` remove them,
`tags: []` clears the tags). Colours: {colors}. The emoji is
one emoji (a flag or keycap counts as one); tags are short labels, unique ignoring case.
`list_topics` with `tag` lists the topics holding that tag (exact spelling).

Feedback arrives automatically from its sources (today `testflight`: testers' screenshots
with a comment, and crash reports). `list_feedback` returns the basics (id, source, kind,
submitted_at, status, summary); ask for more with `include` (comment, device, build, reporter,
triage, screenshots, crash_log, ingest, source_data, or all). `get_feedback` with include
["all"] shows one item in full, screenshots attached as images. Triage with
`update_feedback`: status new → triaged → done (or wontfix), plus a note. Set `issue_url`
only when the user asks you to link an issue.
""".replace("{colors}", ", ".join(COLOR_NAMES))


class DomainErrorMiddleware(Middleware):
    """Surface domain errors (with per-field issues) to the client verbatim.

    Everything else stays masked (``mask_error_details``) so unexpected
    exceptions never leak internals.
    """

    async def on_call_tool(
        self,
        context: MiddlewareContext[mt.CallToolRequestParams],
        call_next: CallNext[mt.CallToolRequestParams, ToolResult],
    ) -> ToolResult:
        try:
            return await call_next(context)
        except ValidationError as exc:  # arguments or a model built inside the tool
            raise ToolError(f"invalid arguments: {describe_issues(issues_from(exc))}") from exc
        except ToolError as exc:
            # FastMCP may wrap the original error more than once; find it.
            cause: BaseException | None = exc.__cause__
            while cause is not None and not isinstance(cause, DomainError | ValidationError):
                cause = cause.__cause__
            if isinstance(cause, DomainError):
                raise ToolError(cause.describe()) from cause
            if isinstance(cause, ValidationError):
                raise ToolError(f"invalid arguments: {describe_issues(issues_from(cause))}") from cause
            raise


mcp = FastMCP("quickr", instructions=INSTRUCTIONS, mask_error_details=True)
mcp.add_middleware(DomainErrorMiddleware())

TopicRef = Annotated[str, Field(description="Topic UUID or slug.")]


def _hints(*, read_only: bool, destructive: bool, idempotent: bool) -> mt.ToolAnnotations:
    """All four hints, on every tool. No tool reaches outside this server's own data
    (feedback is read from what the server already ingested), so ``openWorldHint`` is false."""
    return mt.ToolAnnotations(
        read_only_hint=read_only,
        destructive_hint=destructive,
        idempotent_hint=idempotent,
        open_world_hint=False,
    )


READS = _hints(read_only=True, destructive=False, idempotent=True)
ADDS = _hints(read_only=False, destructive=False, idempotent=False)  # only ever adds
SETS = _hints(read_only=False, destructive=False, idempotent=True)  # a reversible switch
REPLACES = _hints(read_only=False, destructive=True, idempotent=True)  # overwrites or deletes
REWRITES = _hints(read_only=False, destructive=True, idempotent=False)


@asynccontextmanager
async def _db() -> AsyncIterator[AsyncSession]:
    async with get_sessionmaker()() as session:
        yield session


@mcp.tool(annotations=READS)
async def list_topics(
    query: Annotated[str | None, Field(description="Search text.")] = None,
    status: StatusFilter = "active",
    sort: Annotated[
        TopicSort, Field(description="'due' = due first, then by next due time, then by activity.")
    ] = "due",
    due_only: Annotated[bool, Field(description="Only topics waiting for an entry now.")] = False,
    tag: Annotated[str | None, Field(description="Only topics with this tag (exact spelling).")] = None,
    limit: Annotated[int, Field(ge=1, le=200)] = 50,
    offset: Annotated[int, Field(ge=0)] = 0,
) -> TopicPage:
    """List/search topics (name, slug, description and question labels), with due status."""
    async with _db() as db:
        return await topic_svc.list_topics(
            db, q=query, status=status, sort=sort, due_only=due_only, tag=tag, limit=limit, offset=offset
        )


@mcp.tool(annotations=READS)
async def list_due_topics() -> TopicPage:
    """Active topics whose schedule says an entry is due now, longest overdue first."""
    async with _db() as db:
        return await topic_svc.list_topics(db, sort="due", due_only=True, limit=200)


@mcp.tool(annotations=READS)
async def get_topic(ref: TopicRef) -> TopicDetail:
    """Get a topic including its current question config."""
    async with _db() as db:
        topic = await topic_svc.resolve_topic(db, ref)
        return await topic_svc.topic_detail(db, topic.id)


@mcp.tool(annotations=ADDS)
async def create_topic(
    name: Annotated[str, Field(min_length=1, max_length=200)],
    questions: QuestionList,
    slug: Annotated[str | None, Field(pattern=r"^[a-z0-9][a-z0-9-]{0,63}$")] = None,
    description: str = "",
    schedule: Annotated[Schedule | None, Field(description="Optional daily or interval schedule.")] = None,
    timer: Annotated[Timer | None, Field(description="Optional: makes the topic timed.")] = None,
    color: Annotated[ColorName | None, Field(description="Optional palette colour.")] = None,
    icon: Annotated[str | None, Field(description="Optional emoji, e.g. '💧'.")] = None,
    tags: Annotated[list[str] | None, Field(description="Optional tags (labels).")] = None,
) -> TopicDetail:
    """Create a topic with an initial (version 1) question list. An empty list makes a single
    topic: logging it records an entry with no answers (record_entry with answers {})."""
    fields: dict[str, object] = {
        "name": name,
        "slug": slug,
        "description": description,
        "questions": questions,
        "schedule": schedule,
        "timer": timer,
    }
    if color is not None or icon is not None or tags is not None:
        fields["appearance"] = {
            "color": color,
            "icon": None if icon is None else {"kind": "emoji", "value": icon},
            "tags": tags or [],
        }
    async with _db() as db:
        return await topic_svc.create_topic(db, TopicCreate.model_validate(fields))


@mcp.tool(annotations=REPLACES)
async def update_topic(
    ref: TopicRef,
    name: str | None = None,
    slug: str | None = None,
    description: str | None = None,
    schedule: Annotated[Schedule | None, Field(description="New schedule (replaces the old one).")] = None,
    clear_schedule: Annotated[bool, Field(description="Remove the topic's schedule.")] = False,
    color: Annotated[ColorName | None, Field(description="New palette colour.")] = None,
    clear_color: Annotated[bool, Field(description="Remove the topic's colour.")] = False,
    icon: Annotated[str | None, Field(description="New emoji, e.g. '💧'.")] = None,
    clear_icon: Annotated[bool, Field(description="Remove the topic's emoji.")] = False,
    tags: Annotated[list[str] | None, Field(description="New tags (replace the old; [] clears).")] = None,
) -> TopicDetail:
    """Update topic metadata (name/slug/description/schedule/appearance). Questions change via
    versions."""
    fields: dict[str, object] = {"name": name, "slug": slug, "description": description}
    if schedule is not None or clear_schedule:
        fields["schedule"] = None if clear_schedule else schedule
    appearance: dict[str, object] = {}
    if color is not None or clear_color:
        appearance["color"] = None if clear_color else color
    if icon is not None or clear_icon:
        appearance["icon"] = None if clear_icon else {"kind": "emoji", "value": icon}
    if tags is not None:
        appearance["tags"] = tags
    if appearance:
        fields["appearance"] = appearance
    async with _db() as db:
        return await topic_svc.update_topic(db, ref, TopicUpdate.model_validate(fields))


@mcp.tool(annotations=SETS)
async def set_topic_archived(ref: TopicRef, archived: bool) -> TopicDetail:
    """Archive (blocks new entries, hidden from default listings) or unarchive a topic."""
    async with _db() as db:
        return await topic_svc.set_archived(db, ref, archived=archived)


@mcp.tool(annotations=READS)
async def list_topic_versions(ref: TopicRef) -> list[TopicVersionOut]:
    """All versions of a topic's question config, newest first."""
    async with _db() as db:
        return await topic_svc.list_versions(db, ref)


class _Unset:
    """A tool argument left out, told apart from an explicit null."""


_UNSET: Any = _Unset()


@mcp.tool(annotations=READS)
async def check_topic_version(
    ref: TopicRef,
    questions: QuestionList,
    # A factory, not a default: the sentinel stays out of the JSON schema.
    timer: Annotated[
        Timer | None,
        Field(
            default_factory=lambda: _UNSET,
            description="Optional: the draft's timer, or null for untimed. When given, a timer change "
            "with no question changes is a change, as publishing treats it.",
        ),
    ],
    base_version: Annotated[int | None, Field(ge=1, description="Fail if the topic moved past this.")] = None,
) -> CompatibilityReport:
    """Dry-run a new question list (and timer): returns changes, warnings and blocking errors."""
    with_timer = timer is not _UNSET  # REST's `"timer" in body.model_fields_set`
    async with _db() as db:
        return await topic_svc.check_version(
            db, ref, questions, base_version, timer=timer if with_timer else None, with_timer=with_timer
        )


@mcp.tool(annotations=ADDS)
async def publish_topic_version(
    ref: TopicRef,
    questions: QuestionList,
    base_version: Annotated[int, Field(ge=1, description="Must equal the topic's current_version.")],
    timer: Annotated[
        Timer | None,
        Field(
            description="The new version's timer, or null for untimed. Required: pass the current "
            "version's timer to keep timing as it is."
        ),
    ],
    change_note: str = "",
) -> TopicDetail:
    """Publish a new version of the topic's questions (full replacement list) and timer."""
    async with _db() as db:
        return await topic_svc.publish_version(
            db,
            ref,
            VersionCreate(
                questions=questions, base_version=base_version, timer=timer, change_note=change_note
            ),
        )


@mcp.tool(annotations=ADDS)
async def record_entry(
    ref: TopicRef,
    answers: AnswerMap,
    source: Annotated[str, Field(min_length=1, max_length=100)] = "mcp",
    captured_at: Annotated[AwareDatetime | None, Field(description="Defaults to now.")] = None,
    notes: str = "",
    meta: Meta | None = None,
    id: Annotated[
        UUID | None,
        Field(description="Optional client id: re-sending the same id returns the existing entry."),
    ] = None,
    excluded: Annotated[
        bool | None, Field(description="Bad data: listed and counted, left out of every stat.")
    ] = None,
) -> EntryOut:
    """Record one set of answers for a topic against its current version."""
    async with _db() as db:
        body = EntryCreate(
            id=id,
            answers=answers,
            source=source,
            captured_at=captured_at,
            notes=notes,
            meta=meta or {},
            excluded=excluded,
        )
        return await entry_svc.create_entry(db, ref, body, Channel.mcp)


@mcp.tool(annotations=READS)
async def list_entries(
    ref: TopicRef,
    captured_from: AwareDatetime | None = None,
    captured_to: AwareDatetime | None = None,
    source: str | None = None,
    excluded: Annotated[
        bool | None, Field(description="true: bad data only; false: none of it; default both.")
    ] = None,
    limit: Annotated[int, Field(ge=1, le=500)] = 50,
    offset: Annotated[int, Field(ge=0)] = 0,
) -> EntryPage:
    """List entries for a topic, newest first."""
    async with _db() as db:
        filters = EntryFilters(
            captured_from=captured_from, captured_to=captured_to, source=source, excluded=excluded
        )
        return await entry_svc.list_entries(db, ref, filters, limit=limit, offset=offset)


@mcp.tool(annotations=REPLACES)
async def update_entry(
    entry_id: UUID,
    answers: AnswerMap | None = None,
    captured_at: AwareDatetime | None = None,
    notes: str | None = None,
    excluded: Annotated[
        bool | None, Field(description="Flag (true) or unflag (false) the entry as bad data.")
    ] = None,
) -> EntryOut:
    """Correct an entry. `answers` merges; a null value clears that answer. A timed entry's
    captured_at is its run's end: change it with edit_run_timing. `excluded` flags the entry
    as bad data: still listed and counted, left out of every stat."""
    async with _db() as db:
        return await entry_svc.update_entry(
            db,
            entry_id,
            EntryUpdate(answers=answers, captured_at=captured_at, notes=notes, excluded=excluded),
        )


@mcp.tool(annotations=REPLACES)
async def delete_entry(entry_id: UUID) -> str:
    """Permanently delete an entry."""
    async with _db() as db:
        await entry_svc.delete_entry(db, entry_id)
        return "deleted"


@mcp.tool(annotations=READS)
async def topic_stats(
    ref: TopicRef,
    captured_from: AwareDatetime | None = None,
    captured_to: AwareDatetime | None = None,
) -> TopicStats:
    """Aggregate answers per question (numeric summary/histogram, enum counts, text samples)."""
    async with _db() as db:
        return await stats_svc.topic_stats(
            db, ref, EntryFilters(captured_from=captured_from, captured_to=captured_to)
        )


@mcp.tool(annotations=READS)
async def question_series(
    ref: TopicRef,
    key: str,
    bucket: Bucket = "day",
    tz: str = "UTC",
) -> QuestionSeries:
    """Time series of one question bucketed by day/week/month."""
    async with _db() as db:
        return await stats_svc.question_series(db, ref, key, EntryFilters(), bucket=bucket, tz=tz)


# --- runs (docs/specs/timers.md §11.6) ----------------------------------------------------

RunAction = Literal[
    "next",
    "lap",
    "skip",
    "pause",
    "resume",
    "stop",
    "finish",
    "discard",
    "reopen",
    "remove",
    "move",
    "mark",
    "exclude",
]
TapAt = Annotated[
    AwareDatetime | None,
    Field(description="When it happened; defaults to now (server clock). At most 7 days back for a start."),
]


async def _record(db: AsyncSession, run_id: UUID, body: RunEventIn) -> RunEventResult:
    recorded = await run_svc.record_event(db, run_id, body, Channel.mcp)
    await run_svc.after_run_event(run_id, recorded, None)  # after the commit, as the route does
    return recorded.result


@mcp.tool(annotations=ADDS)
async def start_run(ref: TopicRef, at: TapAt = None) -> RunEventResult:
    """Start timing a timed topic, on its current version. If the topic already has an open
    run, this start merges into it (effect void, reason merged) and `run` is that run."""
    async with _db() as db:
        topic = await topic_svc.resolve_topic(db, ref)
        topic_id, version = topic.id, topic.current_version
        await db.rollback()  # the writer needs an idle session
        run_id = uuid4()
        body = RunEventIn(id=run_id, type="start", at=at or run_svc.now(), topic_id=topic_id, version=version)
        return await _record(db, run_id, body)


def _open_pause(run: RunOut) -> UUID | None:
    """The pause event the run's open pause began with: the last applied pause in time order."""
    pauses = [e for e in run.events if e.type == "pause" and e.effect == "applied"]
    last = max(pauses, key=lambda e: (e.at, str(e.id)), default=None)
    return None if run.state.paused_since is None or last is None else last.id


@mcp.tool(annotations=REWRITES)
async def run_action(
    run_id: UUID,
    action: RunAction,
    at: TapAt = None,
    answers: Annotated[AnswerMap | None, Field(description="stop and finish only.")] = None,
    notes: Annotated[str | None, Field(description="stop and finish only.")] = None,
    target: Annotated[
        UUID | None,
        Field(
            description="reopen, remove, move and exclude only. remove (required): the pause, lap or "
            "mark event to delete. reopen: the stop to reopen; defaults to the run's terminal stop "
            "(state.terminal_id). move (required): the lap, next, pause, resume or mark event whose "
            "time changes, the run id (its start) or its terminal stop. exclude (required): the lap "
            "or next event that opened the lap or step, or the run id for the first one."
        ),
    ] = None,
    to: Annotated[
        AwareDatetime | None,
        Field(description="move only (required): the target's new time, between its neighbours."),
    ] = None,
    lap_type: Annotated[
        QuestionKey | None,
        Field(description="lap only: the lap type this lap opens (a key of the run's timer)."),
    ] = None,
    label: Annotated[ShortLabel | None, Field(description="mark only: the marker's label.")] = None,
    excluded: Annotated[
        bool | None,
        Field(description="exclude only (required): true flags the target as bad data, false unflags."),
    ] = None,
    gap: Annotated[
        ReopenGap | None,
        Field(
            description="reopen only: 'pause' (the default) makes the time since the stop a pause; "
            "'active' carries the open lap on from its own start, with no pause."
        ),
    ] = None,
) -> RunEventResult:
    """One tap on a run, against what is open now: next (the next step, or a lap after the
    last), lap, skip (the open step, or the next one during a lap), pause, resume, stop,
    finish (the answers of a stopped or finishing run), discard (after a reopen: reverts it),
    reopen (resumes a stopped run; the gap becomes a pause, or with `gap` "active" the open
    lap's own time), remove (deletes the pause, lap or mark event `target`; a lap merges into
    the previous segment), move (retimes the lap, next, pause, resume or mark event `target`,
    the run's start or its terminal stop to `to`, between its neighbours; on a stopped run
    the entry's times change), mark (a time marker at `at`, with an optional `label`) or
    exclude (flags the lap or step `target` opened as bad data, or unflags it: counted, and
    left out of the stats). A lap may name its `lap_type`; without one the types rotate.
    `at` may be earlier than now
    for lap, next and pause, after the run's last boundary of that kind; the tool refuses a
    time that would change an existing tap (docs/specs/lap-move.md §2). A next, lap or skip with
    nothing open, a resume while not paused, or a reopen of a run that isn't stopped, is
    refused; other taps the run can't take (a pause while paused, a second stop) are
    recorded with effect void."""
    async with _db() as db:
        run = await run_svc.get_run(db, run_id)  # ends its read snapshot: the session is idle
        opened = run.state.open
        seg: int | None = None
        step: str | None = None
        pause_id: UUID | None = None
        if action in ("next", "lap", "skip"):
            if opened is None:
                raise InvalidRequest(f"the run is {run.status}: nothing is open to {action}")
            seg = opened.index
        if action == "skip":
            assert opened is not None
            step = opened.step or run.state.next_step  # during a lap, the next step
            if step is None:
                raise InvalidRequest("there is no step left to skip")
        if action == "resume":
            pause_id = _open_pause(run)
            if pause_id is None:
                raise InvalidRequest("the run isn't paused")
        # timers2.md §7.3: without a target the server resolves the terminal stop, as REST's
        # (`_terminal_stop`, which covers a state stored before fold v4 with no terminal_id).
        if action == "reopen" and target is None and run.status not in ("stopped", "finishing"):
            raise InvalidRequest(f"the run isn't stopped: it is {run.status}")
        if to is not None and action != "move":  # before the backdated path, which builds its own body
            raise InvalidRequest("only a move carries `to`")
        if at is not None and action in ("lap", "next", "pause") and at < run_svc.now():
            kind: run_backdate.BackdateKind = (
                "lap" if action == "lap" else "next" if action == "next" else "pause"
            )
            # Checked and stored under one lock, whatever the run did since the read above.
            if lap_type is not None and action != "lap":
                raise InvalidRequest("only a lap carries `lap_type`")
            recorded = await run_svc.record_backdated_tap(
                db, run.id, kind, at, Channel.mcp, lap_type=lap_type
            )
            await run_svc.after_run_event(run.id, recorded, None)
            return recorded.result
        if at is None:  # monotonic, as every client stamps its taps (timers.md §5.1)
            latest = max(e.at for e in run.events)
            at = max(run_svc.now(), latest + timedelta(milliseconds=1))
        body = RunEventIn(
            id=uuid4(),
            type=action,
            at=at,
            seg=seg,
            step=step,
            pause_id=pause_id,
            answers=answers,
            notes=notes,
            target=target,
            to=to,
            lap_type=lap_type,
            label=label,
            excluded=excluded,
            gap=gap,
        )
        return await _record(db, run.id, body)


@mcp.tool(annotations=READS)
async def list_runs(
    status: Annotated[
        RunListStatus | None,
        Field(description="open (running or paused) or finishing; default both."),
    ] = None,
) -> list[RunOut]:
    """Open and finishing runs with their state, oldest start first. Stopped runs are entries."""
    async with _db() as db:
        return await run_svc.list_runs(db, [status] if status is not None else ["open", "finishing"])


@mcp.tool(annotations=READS)
async def get_run(
    run_id: Annotated[UUID, Field(description="A run id, or the id of a start merged into it.")],
) -> RunOut:
    """One run in any status (a stopped one too), with its state and every event: a stopped
    run's state.terminal_id is the stop a reopen acts on."""
    async with _db() as db:
        return await run_svc.get_run(db, run_id)


@mcp.tool(annotations=REWRITES)
async def edit_run_timing(
    entry_id: UUID,
    timing: Annotated[
        TimingEdit,
        Field(
            description="The run's times, replaced as a whole: started_at, every segment (kind, "
            "step, ended_at) in order, skipped step keys and pauses. The last segment's ended_at "
            "becomes the entry's captured_at."
        ),
    ],
    expected_revision: Annotated[int, Field(ge=1, description="The entry's current revision.")],
) -> EntryOut:
    """Correct a stopped run's times on its entry. The run is then frozen: taps that arrive
    later from other devices are void (run_edited); answers still apply."""
    async with _db() as db:
        return await entry_svc.update_entry(
            db, entry_id, EntryUpdate(timing=timing, expected_revision=expected_revision)
        )


# --- feedback (docs/specs/feedback.md §10) -------------------------------------------------

MCP_IMAGE_MAX_BYTES = 5 * 1024 * 1024
MCP_MAX_IMAGES = 10
MCP_MAX_IMAGE_BYTES_TOTAL = 20 * 1024 * 1024
MAX_LIMIT_WITH_SCREENSHOTS = 10
# What MCP clients display; HEIC isn't one of them.
MCP_IMAGE_FORMATS = {"image/png": "png", "image/jpeg": "jpeg", "image/webp": "webp"}
IncludeParam = Annotated[
    list[FeedbackInclude],
    Field(
        description="Groups besides the basics: comment, device, build, reporter, triage, screenshots "
        "(attached as images), crash_log, ingest, source_data, or all (every group but source_data)."
    ),
]


async def _with_images(
    db: AsyncSession, model: FeedbackPage | FeedbackOut, items: list[FeedbackOut]
) -> ToolResult:
    """The JSON first, then each available screenshot (label, then image), within the per-call
    image limits; the others get a label saying where to fetch them."""
    content: list[mt.ContentBlock] = [mt.TextContent(type="text", text=model.model_dump_json())]
    attached = attached_bytes = 0
    for item in items:
        for shot in item.screenshots or []:
            if not shot.available:
                continue
            label = f"feedback {item.id} screenshot {shot.index} ({shot.width}×{shot.height})"  # noqa: RUF001 - the spec's label
            path = feedback_svc.screenshot_path(item.id, shot.index)
            size = shot.byte_size or 0
            image_format = MCP_IMAGE_FORMATS.get(shot.content_type or "")
            reason = None
            if image_format is None:
                reason = (shot.content_type or "unknown type").removeprefix("image/")
            elif size > MCP_IMAGE_MAX_BYTES:
                reason = "too large"
            elif attached >= MCP_MAX_IMAGES or attached_bytes + size > MCP_MAX_IMAGE_BYTES_TOTAL:
                reason = "limit"
            if reason is not None:
                content.append(
                    mt.TextContent(type="text", text=f"{label} not attached ({reason}): GET {path}")
                )
                continue
            image = await feedback_svc.screenshot(db, item.id, shot.index)
            attached, attached_bytes = attached + 1, attached_bytes + len(image.data)
            content.append(mt.TextContent(type="text", text=label))
            content.append(Image(data=image.data, format=image_format).to_image_content())
    return ToolResult(structured_content=model.model_dump(mode="json"), content=content)


@mcp.tool(annotations=READS, output_schema=FeedbackPage.model_json_schema(mode="serialization"))
async def list_feedback(
    status: Annotated[list[FeedbackStatus] | None, Field(description="Any of these statuses.")] = None,
    source: Annotated[FeedbackSourceName | None, Field(description="Only this source (testflight).")] = None,
    kind: FeedbackKind | None = None,
    build: Annotated[str | None, Field(max_length=64, description="The build number, exactly.")] = None,
    since: Annotated[AwareDatetime | None, Field(description="Submitted at or after.")] = None,
    include: IncludeParam = [],  # noqa: B006 - pydantic copies the default
    cursor: Annotated[str | None, Field(description="A previous page's next_cursor.")] = None,
    limit: Annotated[
        int | None,
        Field(
            ge=1,
            le=200,
            description="Page size: default 20 (10 with screenshots); at most 10 with screenshots.",
        ),
    ] = None,
) -> ToolResult:
    """TestFlight feedback, newest first: the basics, plus the `include` groups. Pass the same
    filters with `cursor` for the next page."""
    with_images = bool({"screenshots", "all"} & set(include))
    if limit is None:
        limit = MAX_LIMIT_WITH_SCREENSHOTS if with_images else 20
    elif with_images and limit > MAX_LIMIT_WITH_SCREENSHOTS:
        raise ToolError(f"limit is at most {MAX_LIMIT_WITH_SCREENSHOTS} when include has screenshots or all")
    async with _db() as db:
        page = await feedback_svc.list_feedback(
            db,
            include=include,
            statuses=status,
            source=source,
            kind=kind,
            build=build,
            since=since,
            cursor=cursor,
            limit=limit,
        )
        return await _with_images(db, page, page.items)


@mcp.tool(annotations=READS, output_schema=FeedbackOut.model_json_schema(mode="serialization"))
async def get_feedback(feedback_id: UUID, include: IncludeParam = []) -> ToolResult:  # noqa: B006
    """One feedback item: the basics, plus the `include` groups (["all"] for everything but source_data,
    screenshots attached as images)."""
    async with _db() as db:
        item = await feedback_svc.get_feedback(db, feedback_id, include)
        return await _with_images(db, item, [item] if "screenshots" in expand_include(include) else [])


@mcp.tool(annotations=REPLACES)
async def update_feedback(
    feedback_id: UUID,
    status: FeedbackStatus | None = None,
    note: Annotated[str | None, Field(max_length=4000, description="New triage note.")] = None,
    clear_note: Annotated[bool, Field(description="Remove the note.")] = False,
    issue_url: Annotated[str | None, Field(description="An http(s) link to an issue.")] = None,
    clear_issue_url: Annotated[bool, Field(description="Remove the issue link.")] = False,
) -> FeedbackOut:
    """Triage one feedback item: status (new, triaged, done, wontfix) and a note. Set `issue_url`
    only when the user asked you to link an issue in this conversation; never on your own.
    Returns the basics and `triage`."""
    if note is not None and clear_note:
        raise ToolError("pass note or clear_note, not both")
    if issue_url is not None and clear_issue_url:
        raise ToolError("pass issue_url or clear_issue_url, not both")
    fields: dict[str, object] = {}
    if status is not None:
        fields["status"] = status
    if note is not None or clear_note:
        fields["note"] = None if clear_note else note
    if issue_url is not None or clear_issue_url:
        fields["issue_url"] = None if clear_issue_url else issue_url
    async with _db() as db:
        return await feedback_svc.update_feedback(db, feedback_id, FeedbackUpdate.model_validate(fields))
