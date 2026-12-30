"""MCP server via the FastMCP in-memory transport."""

from __future__ import annotations

from collections.abc import AsyncIterator
from datetime import UTC, datetime, timedelta
from typing import Any
from uuid import UUID

import pytest
from fastmcp import Client
from fastmcp.exceptions import ToolError

from app.db import get_sessionmaker
from app.mcp_server import mcp
from app.models import Run
from tests.conftest import AscOn
from tests.fake_asc import CDN, HEIC, png_bytes, submission
from tests.helpers import backdate_schedule, normal_timer, sleep_questions
from tests.test_api_runs import frozen_clock


@pytest.fixture
async def mcp_client(clean_db: None) -> AsyncIterator[Client[Any]]:
    async with Client(mcp) as c:
        yield c


async def call(client: Client[Any], tool: str, **args: Any) -> dict[str, Any]:
    result = await client.call_tool(tool, args)
    assert not result.is_error
    assert result.structured_content is not None
    return result.structured_content


async def test_lists_tools_with_schemas(mcp_client: Client[Any]) -> None:
    tools = {t.name: t for t in await mcp_client.list_tools()}
    assert set(tools) == {
        "list_topics",
        "get_topic",
        "create_topic",
        "update_topic",
        "set_topic_archived",
        "list_topic_versions",
        "check_topic_version",
        "publish_topic_version",
        "record_entry",
        "list_entries",
        "update_entry",
        "delete_entry",
        "list_due_topics",
        "topic_stats",
        "question_series",
        "start_run",
        "run_action",
        "list_runs",
        "get_run",
        "edit_run_timing",
        "list_feedback",
        "get_feedback",
        "update_feedback",
    }
    for tool in tools.values():
        assert tool.description
        assert tool.input_schema["type"] == "object"
    assert set(tools["record_entry"].input_schema["required"]) == {"ref", "answers"}
    # The repo rule: every tool declares all four hints.
    for tool in tools.values():
        hints = tool.annotations
        assert hints is not None, tool.name
        declared = (
            hints.read_only_hint,
            hints.destructive_hint,
            hints.idempotent_hint,
            hints.open_world_hint,
        )
        assert None not in declared, tool.name
        assert not (hints.read_only_hint and hints.destructive_hint), tool.name
    read_only = {name for name, t in tools.items() if t.annotations and t.annotations.read_only_hint}
    assert read_only == {
        "list_topics",
        "get_topic",
        "list_topic_versions",
        "check_topic_version",
        "list_entries",
        "list_due_topics",
        "topic_stats",
        "question_series",
        "list_runs",
        "get_run",
        "list_feedback",
        "get_feedback",
    }
    assert tools["create_topic"].output_schema is not None
    assert "questions" in tools["create_topic"].output_schema["properties"]


async def test_create_record_stats_publish(mcp_client: Client[Any]) -> None:
    topic = await call(mcp_client, "create_topic", name="Sleep log", questions=sleep_questions())
    assert topic["slug"] == "sleep-log"
    assert topic["current_version"] == 1
    assert [q["key"] for q in topic["questions"]] == ["hours", "wakeups", "quality", "dream"]

    s1 = await call(
        mcp_client,
        "record_entry",
        ref="sleep-log",
        answers={"hours": 7.5, "wakeups": 1, "quality": "ok"},
        captured_at="2026-05-01T08:00:00Z",
    )
    assert (s1["channel"], s1["source"], s1["version"]) == ("mcp", "mcp", 1)
    assert s1["answers"][0] == {"key": "hours", "type": "double", "value": 7.5}
    s2 = await call(
        mcp_client,
        "record_entry",
        ref=topic["id"],
        answers={"hours": 6.5, "wakeups": 3, "quality": "poor"},
        source="claude",
        meta={"conversation": "abc"},
    )
    assert (s2["source"], s2["meta"]) == ("claude", {"conversation": "abc"})

    stats = await call(mcp_client, "topic_stats", ref="sleep-log")
    assert stats["entry_count"] == 2
    by_key = {q["key"]: q for q in stats["questions"]}
    assert by_key["hours"]["mean"] == 7.0
    assert by_key["hours"]["type"] == "double"
    assert {o["value"]: o["count"] for o in by_key["quality"]["options"]} == {"poor": 1, "ok": 1, "great": 0}

    stats = await call(mcp_client, "topic_stats", ref="sleep-log", captured_to="2026-05-02T00:00:00Z")
    assert stats["entry_count"] == 1

    new_qs = [*sleep_questions(), {"key": "nap", "label": "Nap", "type": "int", "required": False}]
    report = await call(mcp_client, "check_topic_version", ref="sleep-log", questions=new_qs)
    assert report["ok"] is True
    assert report["changes"] == [{"kind": "added", "question_key": "nap", "details": []}]

    published = await call(
        mcp_client,
        "publish_topic_version",
        ref="sleep-log",
        questions=new_qs,
        base_version=1,
        timer=None,
        change_note="nap",
    )
    assert published["current_version"] == 2
    assert published["questions"][-1]["key"] == "nap"

    versions = await mcp_client.call_tool("list_topic_versions", {"ref": "sleep-log"})
    assert [v["version"] for v in versions.structured_content["result"]] == [2, 1]  # type: ignore[index]

    page = await call(mcp_client, "list_entries", ref="sleep-log")
    assert page["total"] == 2

    updated = await call(mcp_client, "update_entry", entry_id=s1["id"], answers={"wakeups": 2})
    assert {a["key"]: a["value"] for a in updated["answers"]}["wakeups"] == 2
    assert updated["version"] == 1

    series = await call(mcp_client, "question_series", ref="sleep-log", key="hours", bucket="month")
    assert sum(p["count"] for p in series["points"]) == 2

    deleted = await mcp_client.call_tool("delete_entry", {"entry_id": s2["id"]})
    assert deleted.data == "deleted"

    listed = await call(mcp_client, "list_topics", query="sleep")
    assert [t["slug"] for t in listed["items"]] == ["sleep-log"]


async def test_topic_outputs_carry_the_current_versions_timer(mcp_client: Client[Any]) -> None:
    steps = {"steps": [{"key": "pour", "label": "Pour"}]}
    await call(mcp_client, "create_topic", name="Coffee", questions=[], timer=steps)
    await call(mcp_client, "create_topic", name="Plain", questions=[])
    steps = normal_timer(steps)
    assert (await call(mcp_client, "get_topic", ref="coffee"))["timer"] == steps
    listed = await call(mcp_client, "list_topics", sort="name")
    assert [(t["slug"], t["timer"]) for t in listed["items"]] == [("coffee", steps), ("plain", None)]

    # The v2 Timer (timers2.md §7.3, T28): lap types, variables and alerts, normalised.
    v2 = {
        "steps": [],
        "laps": [{"key": "run", "label": "Run", "alerts": [{"key": "half", "label": "Half", "at": "T/2"}]}],
        "variables": [{"name": "T", "ms": 60_000}],
    }
    created = await call(mcp_client, "create_topic", name="Intervals", questions=[], timer=v2)
    assert created["timer"] == normal_timer(v2)
    assert created["timer"]["laps"][0]["alerts"][0]["at_ms"] == 30_000
    assert created["timer"]["variables"] == [{"name": "t", "ms": 60_000}]
    with pytest.raises(ToolError, match="unknown_variable at 0"):
        await mcp_client.call_tool(
            "publish_topic_version",
            {
                "ref": "intervals",
                "questions": [],
                "base_version": 1,
                "timer": {**v2, "variables": [{"name": "u", "ms": 1}]},
            },
        )


async def test_record_entry_errors_include_field_details(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Sleep log", questions=sleep_questions())
    with pytest.raises(ToolError) as exc:
        await mcp_client.call_tool(
            "record_entry", {"ref": "sleep-log", "answers": {"hours": 30, "quality": "superb", "ghost": 1}}
        )
    msg = str(exc.value)
    assert msg.startswith("one or more answers are invalid: ")
    assert "answers.ghost: unknown question" in msg
    assert "answers.hours: must be <= 24" in msg
    assert "answers.wakeups: required" in msg
    assert "answers.quality: must be one of: great, ok, poor" in msg

    result = await mcp_client.call_tool(
        "record_entry", {"ref": "sleep-log", "answers": {}}, raise_on_error=False
    )
    assert result.is_error


async def test_domain_errors_are_surfaced(mcp_client: Client[Any]) -> None:
    with pytest.raises(ToolError, match="topic 'nope' not found"):
        await mcp_client.call_tool("get_topic", {"ref": "nope"})

    await call(mcp_client, "create_topic", name="Sleep log", questions=sleep_questions())
    with pytest.raises(ToolError, match="already in use"):
        await mcp_client.call_tool("create_topic", {"name": "Sleep log", "questions": sleep_questions()})
    with pytest.raises(ToolError, match="no changes to publish"):
        await mcp_client.call_tool(
            "publish_topic_version",
            {"ref": "sleep-log", "questions": sleep_questions(), "base_version": 1, "timer": None},
        )
    with pytest.raises(ToolError, match="based on version 7"):
        await mcp_client.call_tool(
            "publish_topic_version",
            {"ref": "sleep-log", "questions": sleep_questions()[:2], "base_version": 7, "timer": None},
        )
    dup = [*sleep_questions(), sleep_questions()[0]]
    with pytest.raises(ToolError, match=r"duplicate question key .hours."):
        await mcp_client.call_tool("check_topic_version", {"ref": "sleep-log", "questions": dup})
    await call(mcp_client, "set_topic_archived", ref="sleep-log", archived=True)
    with pytest.raises(ToolError, match="archived"):
        await mcp_client.call_tool(
            "record_entry", {"ref": "sleep-log", "answers": {"hours": 1, "wakeups": 0, "quality": "ok"}}
        )


async def test_argument_validation_errors(mcp_client: Client[Any]) -> None:
    with pytest.raises(ToolError):
        await mcp_client.call_tool("create_topic", {"name": "", "questions": sleep_questions()})
    with pytest.raises(ToolError):
        await mcp_client.call_tool("list_topics", {"limit": 0})


async def test_unexpected_errors_are_masked(mcp_client: Client[Any], monkeypatch: pytest.MonkeyPatch) -> None:
    from app.services import topics as topic_svc

    async def boom(*args: object, **kwargs: object) -> None:
        raise RuntimeError("secret internals")

    monkeypatch.setattr(topic_svc, "list_topics", boom)
    with pytest.raises(ToolError) as exc:
        await mcp_client.call_tool("list_topics", {})
    assert "secret" not in str(exc.value)


async def test_schedules_and_due_topics(mcp_client: Client[Any]) -> None:
    interval = {"kind": "interval", "every_minutes": 60, "timezone": "UTC"}
    t = await call(mcp_client, "create_topic", name="Water", questions=sleep_questions(), schedule=interval)
    assert t["schedule"]["every_minutes"] == 60
    assert t["due"]["is_due"] is False  # due one interval after the schedule was set
    await call(mcp_client, "create_topic", name="Plain", questions=sleep_questions())
    assert (await call(mcp_client, "list_due_topics"))["items"] == []
    await backdate_schedule("water", datetime.now(UTC) - timedelta(hours=2))

    due = await call(mcp_client, "list_due_topics")
    assert [x["slug"] for x in due["items"]] == ["water"]
    listed = await call(mcp_client, "list_topics", due_only=True)
    assert listed["total"] == 1
    by_name = await call(mcp_client, "list_topics", sort="name")
    assert [x["slug"] for x in by_name["items"]] == ["plain", "water"]

    updated = await call(mcp_client, "update_topic", ref="water", schedule={**interval, "every_minutes": 30})
    assert updated["schedule"]["every_minutes"] == 30
    kept = await call(mcp_client, "update_topic", ref="water", description="drink")
    assert kept["schedule"]["every_minutes"] == 30
    cleared = await call(mcp_client, "update_topic", ref="water", clear_schedule=True)
    assert (cleared["schedule"], cleared["due"]) == (None, None)
    assert (await call(mcp_client, "list_due_topics"))["items"] == []


async def test_record_entry_idempotent_and_multi_select(mcp_client: Client[Any]) -> None:
    questions = [
        *sleep_questions(),
        {
            "key": "factors",
            "label": "Factors",
            "type": "enum",
            "multiple": True,
            "required": False,
            "options": [{"value": "coffee", "label": "Coffee"}, {"value": "screens", "label": "Screens"}],
        },
    ]
    await call(mcp_client, "create_topic", name="Sleep log", questions=questions)
    answers = {"hours": 7, "wakeups": 0, "quality": "ok", "factors": ["screens", "coffee"]}
    entry_id = "6f1c1d1e-0000-4000-8000-000000000001"
    first = await call(mcp_client, "record_entry", ref="sleep-log", answers=answers, id=entry_id)
    assert first["id"] == entry_id
    assert first["answers"][-1] == {"key": "factors", "type": "enum_list", "value": ["coffee", "screens"]}
    again = await call(mcp_client, "record_entry", ref="sleep-log", answers=answers, id=entry_id)
    assert again == first
    assert (await call(mcp_client, "list_entries", ref="sleep-log"))["total"] == 1


async def test_validation_errors_inside_tools_are_described(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Sleep log", questions=sleep_questions())
    with pytest.raises(ToolError, match="invalid arguments: captured_at: must not be more than 24 hours"):
        await mcp_client.call_tool(
            "record_entry",
            {
                "ref": "sleep-log",
                "answers": {"hours": 1, "wakeups": 0, "quality": "ok"},
                "captured_at": "2999-01-01T00:00:00Z",
            },
        )
    with pytest.raises(ToolError, match="invalid arguments: name: "):
        await mcp_client.call_tool("update_topic", {"ref": "sleep-log", "name": ""})


async def test_single_topics_through_mcp(mcp_client: Client[Any]) -> None:
    # A single topic (no questions): created, logged with no answers, and its stats.
    topic = await call(mcp_client, "create_topic", name="Took vitamins", questions=[])
    assert topic["questions"] == []
    entry = await call(mcp_client, "record_entry", ref="took-vitamins", answers={})
    assert entry["answers"] == []
    stats = await call(mcp_client, "topic_stats", ref="took-vitamins")
    assert stats["entry_count"] == 1
    assert stats["questions"] == []
    # Unchanged (still none) is "no changes"; adding a question is a normal new version.
    same = await call(mcp_client, "check_topic_version", ref="took-vitamins", questions=[])
    assert same["ok"] is False
    dose = [{"key": "dose", "label": "Dose", "type": "int", "required": False}]
    report = await call(mcp_client, "check_topic_version", ref="took-vitamins", questions=dose)
    assert report["ok"] is True
    assert report["changes"] == [{"kind": "added", "question_key": "dose", "details": []}]


async def test_publish_requires_timer(mcp_client: Client[Any]) -> None:
    timer = {"steps": [{"key": "load", "label": "Load"}]}
    await call(mcp_client, "create_topic", name="Dishwasher", questions=[], timer=timer)
    tools = {t.name: t for t in await mcp_client.list_tools()}
    assert "timer" in tools["publish_topic_version"].input_schema["required"]
    assert "timer" not in tools["create_topic"].input_schema.get("required", [])

    qs = [
        {"key": "full", "label": "Full load?", "type": "enum", "options": [{"value": "yes", "label": "Yes"}]}
    ]
    with pytest.raises(ToolError, match="timer"):
        await mcp_client.call_tool(
            "publish_topic_version", {"ref": "dishwasher", "questions": qs, "base_version": 1}
        )
    with pytest.raises(ToolError, match="duplicate step key 'load'"):
        await mcp_client.call_tool(
            "publish_topic_version",
            {
                "ref": "dishwasher",
                "questions": qs,
                "base_version": 1,
                "timer": {"steps": [timer["steps"][0]] * 2},
            },
        )
    await call(
        mcp_client, "publish_topic_version", ref="dishwasher", questions=qs, base_version=1, timer=timer
    )
    await call(
        mcp_client, "publish_topic_version", ref="dishwasher", questions=qs, base_version=2, timer=None
    )
    versions = (await mcp_client.call_tool("list_topic_versions", {"ref": "dishwasher"})).structured_content
    timer = normal_timer(timer)
    assert [v["timer"] for v in versions["result"]] == [None, timer, timer]  # type: ignore[index]


# --- runs (timers.md §11.6) ---------------------------------------------------------------------

ROUTINE = {"steps": [{"key": "shower", "label": "Shower"}, {"key": "breakfast", "label": "Breakfast"}]}
MOOD = [{"key": "mood", "label": "Mood", "type": "int", "min": 0, "max": 10}]


@pytest.fixture
def may_day(monkeypatch: pytest.MonkeyPatch) -> None:
    """The server clock at noon on 2026-05-01, for runs with explicit `at`s that morning."""
    frozen_clock(monkeypatch, datetime(2026, 5, 1, 12, tzinfo=UTC))


@pytest.mark.usefixtures("may_day")
async def test_start_run(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Routine", questions=[], timer=ROUTINE)
    started = await call(mcp_client, "start_run", ref="routine", at="2026-05-01T08:00:00.0009Z")
    run = started["run"]
    assert (started["event"]["effect"], run["status"], run["version"]) == ("applied", "running", 1)
    assert run["started_at"] == "2026-05-01T08:00:00Z"  # truncated to the millisecond
    assert started["event"]["id"] == run["id"]
    assert run["events"][0]["source"] == "mcp"
    assert run["state"]["open"]["step"] == "shower"
    # A second start merges into the open run; `at` defaults to now.
    again = await call(mcp_client, "start_run", ref="routine")
    assert (again["event"]["reason"], again["run"]["id"]) == ("merged", run["id"])
    await call(mcp_client, "create_topic", name="Plain", questions=[])
    with pytest.raises(ToolError, match="not timed"):
        await mcp_client.call_tool("start_run", {"ref": "plain"})


async def test_run_action_fills_seg_step_and_pause_id(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Routine", questions=[], timer=ROUTINE)
    run_id = (await call(mcp_client, "start_run", ref="routine"))["run"]["id"]

    async def act(action: str, **args: Any) -> dict[str, Any]:
        return await call(mcp_client, "run_action", run_id=run_id, action=action, **args)

    with pytest.raises(ToolError, match="isn't paused"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "resume"})
    nxt = await act("next")
    assert (nxt["event"]["effect"], nxt["run"]["events"][-1]["seg"]) == ("applied", 0)
    assert nxt["run"]["state"]["open"]["step"] == "breakfast"
    pause = await act("pause")
    resume = await act("resume")
    assert resume["event"]["effect"] == "applied"
    assert resume["run"]["events"][-1]["pause_id"] == pause["event"]["id"]
    skip = await act("skip")
    assert skip["run"]["events"][-1]["step"] == "breakfast"
    assert (skip["run"]["state"]["skipped"], skip["run"]["state"]["open"]["kind"]) == (["breakfast"], "lap")
    with pytest.raises(ToolError, match="no step left to skip"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "skip"})
    lap = await act("lap")
    assert lap["run"]["events"][-1]["seg"] == 1
    # Taps without `at` are strictly after the run's latest one (timers.md §5.1).
    # As instants, not strings: a whole-second instant is written without a fraction ("…05Z"),
    # which sorts after "…05.011000Z" as text.
    ats = [datetime.fromisoformat(e["at"]) for e in lap["run"]["events"]]
    assert ats == sorted(set(ats))
    stopped = await act("stop", notes="done")
    assert (stopped["run"]["status"], stopped["entry"]["notes"]) == ("stopped", "done")
    assert [s["kind"] for s in stopped["entry"]["timing"]["segments"]] == ["step", "lap", "lap"]
    with pytest.raises(ToolError, match="nothing is open"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "next"})
    assert (await act("stop"))["event"]["reason"] == "already_closed"


async def test_run_action_finish_and_discard(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Routine", questions=MOOD, timer=ROUTINE)
    first = (await call(mcp_client, "start_run", ref="routine"))["run"]["id"]
    with pytest.raises(ToolError, match="hasn't stopped"):
        await mcp_client.call_tool(
            "run_action", {"run_id": first, "action": "finish", "answers": {"mood": 5}}
        )
    stop = await call(mcp_client, "run_action", run_id=first, action="stop")
    assert (stop["run"]["status"], stop["entry"]) == ("finishing", None)
    with pytest.raises(ToolError, match="mood"):
        await mcp_client.call_tool(
            "run_action", {"run_id": first, "action": "finish", "answers": {"mood": 11}}
        )
    finish = await call(mcp_client, "run_action", run_id=first, action="finish", answers={"mood": 5})
    assert finish["entry"]["answers"] == [{"key": "mood", "type": "int", "value": 5}]
    with pytest.raises(ToolError, match="answers"):
        await mcp_client.call_tool("run_action", {"run_id": first, "action": "pause", "answers": {"mood": 1}})

    second = (await call(mcp_client, "start_run", ref="routine"))["run"]["id"]
    discard = await call(mcp_client, "run_action", run_id=second, action="discard")
    assert discard["run"]["status"] == "discarded"


async def test_list_runs(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Routine", questions=MOOD, timer=ROUTINE)
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    finishing = (await call(mcp_client, "start_run", ref="routine"))["run"]["id"]
    await call(mcp_client, "run_action", run_id=finishing, action="stop")
    running = (await call(mcp_client, "start_run", ref="tea"))["run"]["id"]

    async def ids(**args: Any) -> list[tuple[str, str]]:
        result = (await mcp_client.call_tool("list_runs", args)).structured_content
        assert result is not None
        return [(r["id"], r["status"]) for r in result["result"]]

    assert await ids() == [(finishing, "finishing"), (running, "running")]
    assert await ids(status="open") == [(running, "running")]
    assert await ids(status="finishing") == [(finishing, "finishing")]
    with pytest.raises(ToolError):
        await mcp_client.call_tool("list_runs", {"status": "stopped"})


@pytest.mark.usefixtures("may_day")
async def test_edit_run_timing(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Routine", questions=[], timer=ROUTINE)
    run_id = (await call(mcp_client, "start_run", ref="routine", at="2026-05-01T08:00:00Z"))["run"]["id"]
    await call(mcp_client, "run_action", run_id=run_id, action="next", at="2026-05-01T08:05:00Z")
    entry = (await call(mcp_client, "run_action", run_id=run_id, action="stop", at="2026-05-01T08:20:00Z"))[
        "entry"
    ]
    timing = {
        "started_at": "2026-05-01T08:00:00Z",
        "segments": [
            {"kind": "step", "step": "shower", "ended_at": "2026-05-01T08:10:00Z"},
            {"kind": "step", "step": "breakfast", "ended_at": "2026-05-01T08:25:00Z"},
        ],
        "skipped": [],
        "pauses": [{"start": "2026-05-01T08:12:00Z", "end": "2026-05-01T08:13:00Z"}],
    }
    edited = await call(
        mcp_client,
        "edit_run_timing",
        entry_id=entry["id"],
        timing=timing,
        expected_revision=entry["revision"],
    )
    assert (edited["captured_at"], edited["revision"]) == ("2026-05-01T08:25:00Z", entry["revision"] + 1)
    assert (edited["timing"]["edited"], edited["timing"]["active_ms"]) == (True, 24 * 60_000)
    with pytest.raises(ToolError, match="current revision"):
        await mcp_client.call_tool(
            "edit_run_timing",
            {"entry_id": entry["id"], "timing": timing, "expected_revision": entry["revision"]},
        )
    bad = {**timing, "segments": [{"kind": "step", "step": "coffee", "ended_at": "2026-05-01T08:25:00Z"}]}
    with pytest.raises(ToolError, match="not a step"):
        await mcp_client.call_tool(
            "edit_run_timing",
            {"entry_id": entry["id"], "timing": bad, "expected_revision": edited["revision"]},
        )
    with pytest.raises(ToolError, match="edit the run's times"):
        await mcp_client.call_tool(
            "update_entry", {"entry_id": entry["id"], "captured_at": "2026-05-01T09:00:00Z"}
        )
    # The run is frozen: a late tap is void, run_edited.
    late = await call(mcp_client, "run_action", run_id=run_id, action="stop", at="2026-05-01T08:30:00Z")
    assert late["event"]["reason"] == "run_edited"


async def test_timing_switched_off_mid_run(mcp_client: Client[Any]) -> None:
    """T11 through MCP: a run started on the timed version stops against it after a publish
    with timer null; a new start is refused."""
    await call(mcp_client, "create_topic", name="Routine", questions=[], timer=ROUTINE)
    run_id = (await call(mcp_client, "start_run", ref="routine"))["run"]["id"]
    await call(mcp_client, "publish_topic_version", ref="routine", questions=[], base_version=1, timer=None)
    stopped = await call(mcp_client, "run_action", run_id=run_id, action="stop")
    assert (stopped["entry"]["version"], stopped["entry"]["timing"]["segments"][0]["label"]) == (1, "Shower")
    with pytest.raises(ToolError, match="not timed"):
        await mcp_client.call_tool("start_run", {"ref": "routine"})


async def test_run_action_resumes_the_latest_pause(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea"))["run"]["id"]
    for _ in range(2):
        pause = await call(mcp_client, "run_action", run_id=run_id, action="pause")
        resume = await call(mcp_client, "run_action", run_id=run_id, action="resume")
        assert resume["event"]["effect"] == "applied"
        assert resume["run"]["events"][-1]["pause_id"] == pause["event"]["id"]
    assert len(resume["run"]["state"]["pauses"]) == 2


async def test_run_action_skip_during_a_lap_skips_the_next_step(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Routine", questions=[], timer=ROUTINE)
    run_id = (await call(mcp_client, "start_run", ref="routine"))["run"]["id"]
    lap = await call(mcp_client, "run_action", run_id=run_id, action="lap")
    assert (lap["run"]["state"]["open"]["kind"], lap["run"]["state"]["next_step"]) == ("lap", "breakfast")
    skip = await call(mcp_client, "run_action", run_id=run_id, action="skip")
    assert skip["event"]["effect"] == "applied"
    assert (skip["run"]["events"][-1]["step"], skip["run"]["state"]["skipped"]) == (
        "breakfast",
        ["breakfast"],
    )


async def test_run_action_stamps_after_the_latest_tap(
    mcp_client: Client[Any], monkeypatch: pytest.MonkeyPatch
) -> None:
    """With the clock standing still, taps without `at` still get strictly later times (§5.1)."""
    frozen_clock(monkeypatch, datetime(2026, 5, 1, 12, tzinfo=UTC))
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea"))["run"]["id"]
    await call(mcp_client, "run_action", run_id=run_id, action="lap")
    lap = await call(mcp_client, "run_action", run_id=run_id, action="lap")
    assert [e["at"] for e in lap["run"]["events"]] == [
        "2026-05-01T12:00:00Z",
        "2026-05-01T12:00:00.001000Z",
        "2026-05-01T12:00:00.002000Z",
    ]
    assert [e["effect"] for e in lap["run"]["events"]] == ["applied"] * 3


@pytest.mark.usefixtures("may_day")
async def test_run_action_backdated_taps(mcp_client: Client[Any]) -> None:
    """lap-move.md §2.4: a lap, next or pause at an explicit earlier `at` passes the no-change
    check against the stored run or is refused, with nothing stored."""
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea", at="2026-05-01T11:00:00Z"))["run"]["id"]

    async def act(action: str, at: str) -> dict[str, Any]:
        return await call(mcp_client, "run_action", run_id=run_id, action=action, at=at)

    first = await act("lap", "2026-05-01T11:50:00Z")
    assert first["event"]["effect"] == "applied"
    # Between the latest event and now: checked too, and fine.
    second = await act("lap", "2026-05-01T11:59:30Z")
    assert (second["event"]["effect"], second["run"]["events"][-1]["seg"]) == ("applied", 1)
    before = len(second["run"]["events"])
    with pytest.raises(ToolError, match=r"`at` must be after 2026-05-01T11:59:30Z \(the run's last lap"):
        await mcp_client.call_tool(
            "run_action", {"run_id": run_id, "action": "lap", "at": "2026-05-01T11:55:00Z"}
        )
    # A pause may span laps: the pause floor ignores them.
    pause = await act("pause", "2026-05-01T11:40:00Z")
    assert (pause["event"]["effect"], pause["run"]["status"]) == ("applied", "paused")
    assert pause["run"]["state"]["paused_since"] == "2026-05-01T11:40:00Z"
    resume = await call(mcp_client, "run_action", run_id=run_id, action="resume")
    assert resume["event"]["effect"] == "applied"
    with pytest.raises(ToolError, match="the run's last pause or resume"):
        await mcp_client.call_tool(
            "run_action", {"run_id": run_id, "action": "pause", "at": "2026-05-01T11:45:00Z"}
        )
    got = await call(mcp_client, "get_run", run_id=run_id)
    assert len(got["events"]) == before + 2  # the refused taps stored nothing
    # A stopped run keeps the old handling: the fold voids the tap.
    await call(mcp_client, "run_action", run_id=run_id, action="stop")
    late = await call(mcp_client, "run_action", run_id=run_id, action="pause", at="2026-05-01T11:58:00Z")
    assert late["event"]["effect"] == "void"


@pytest.mark.usefixtures("may_day")
async def test_backdated_tap_is_checked_and_stored_under_one_lock(
    mcp_client: Client[Any], monkeypatch: pytest.MonkeyPatch
) -> None:
    """A tap that lands between run_action's first read and its write can't make it store a
    stale `seg`: the check and the write share one transaction, from the state it checked."""
    from app.services import runs as run_svc

    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea", at="2026-05-01T11:00:00Z"))["run"]["id"]
    stale = await call(mcp_client, "get_run", run_id=run_id)  # open index 0
    await call(mcp_client, "run_action", run_id=run_id, action="lap", at="2026-05-01T11:30:00Z")
    real_get_run = run_svc.get_run

    async def stale_get_run(db: Any, rid: UUID) -> Any:
        out = await real_get_run(db, rid)
        return out.model_copy(update={"state": out.state.model_copy(update={"open": stale_open(out)})})

    def stale_open(out: Any) -> Any:
        return out.state.open.model_copy(update={"index": stale["state"]["open"]["index"]})

    monkeypatch.setattr(run_svc, "get_run", stale_get_run)
    lap = await call(mcp_client, "run_action", run_id=run_id, action="lap", at="2026-05-01T11:45:00Z")
    assert (lap["event"]["effect"], lap["run"]["events"][-1]["seg"]) == ("applied", 1)
    with pytest.raises(ToolError, match="must be after 2026-05-01T11:45:00Z"):
        await mcp_client.call_tool(
            "run_action", {"run_id": run_id, "action": "lap", "at": "2026-05-01T11:40:00Z"}
        )


@pytest.mark.usefixtures("may_day")
async def test_backdated_tap_on_a_run_closed_since_the_read(
    mcp_client: Client[Any], monkeypatch: pytest.MonkeyPatch
) -> None:
    """The run stops between run_action's read and its write: the locked path decides on the
    stored run, never on the read. A lap is refused with nothing stored; a pause keeps its old
    handling, a late tap on a stopped run (timers2.md §3.6): before the stop it merges."""
    from app.services import runs as run_svc

    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea", at="2026-05-01T11:00:00Z"))["run"]["id"]
    real_get_run = run_svc.get_run
    stale = None

    async def stale_get_run(db: Any, rid: UUID) -> Any:
        return stale if stale is not None else await real_get_run(db, rid)

    async with get_sessionmaker()() as db:
        stale = await real_get_run(db, UUID(run_id))  # open
    await call(mcp_client, "run_action", run_id=run_id, action="stop", at="2026-05-01T11:50:00Z")
    monkeypatch.setattr(run_svc, "get_run", stale_get_run)
    with pytest.raises(ToolError, match="nothing is open to lap"):
        await mcp_client.call_tool(
            "run_action", {"run_id": run_id, "action": "lap", "at": "2026-05-01T11:40:00Z"}
        )
    pause = await call(mcp_client, "run_action", run_id=run_id, action="pause", at="2026-05-01T11:40:00Z")
    assert (pause["event"]["effect"], pause["run"]["status"]) == ("applied", "stopped")
    events = pause["run"]["events"]
    assert [e["type"] for e in events] == ["start", "stop", "pause"]


# --- timers v2 (timers2.md §7.3, T28 and T32) ---------------------------------------------------

TIMER_V2 = {
    "steps": [
        {"key": "warm_up", "label": "Warm up", "alerts": [{"key": "half", "label": "Half", "at": "t/2"}]}
    ],
    "laps": [{"key": "run", "label": "Run", "alerts": []}, {"key": "rest", "label": "Rest", "alerts": []}],
    "variables": [{"name": "t", "ms": 600_000}],
}


async def test_create_and_publish_take_the_v2_timer(mcp_client: Client[Any]) -> None:
    topic = await call(mcp_client, "create_topic", name="Intervals", questions=[], timer=TIMER_V2)
    assert topic["timer"] == normal_timer(TIMER_V2)
    assert topic["timer"]["steps"][0]["alerts"][0]["at_ms"] == 300_000  # the server fills at_ms
    renamed = {**TIMER_V2, "laps": [{"key": "run", "label": "Jog", "alerts": []}]}
    published = await call(
        mcp_client, "publish_topic_version", ref="intervals", questions=[], base_version=1, timer=renamed
    )
    assert (published["current_version"], published["timer"]["laps"]) == (
        2,
        [{"key": "run", "label": "Jog", "alerts": [], "target_ms": None}],
    )
    bad = {**TIMER_V2, "laps": [{"key": "warm_up", "label": "Dup", "alerts": []}]}
    with pytest.raises(ToolError, match="warm_up"):
        await mcp_client.call_tool("create_topic", {"name": "Bad", "questions": [], "timer": bad})


async def test_check_topic_version_takes_the_timer(mcp_client: Client[Any]) -> None:
    """``timer`` is passed through as REST's: given (a timer, or null for untimed), a timer
    change with no question changes is a change; left out, only the questions are compared."""
    await call(mcp_client, "create_topic", name="Intervals", questions=[], timer=TIMER_V2)

    async def check(**args: Any) -> dict[str, Any]:
        return await call(mcp_client, "check_topic_version", ref="intervals", questions=[], **args)

    assert (await check())["ok"] is False  # no changes
    assert (await check(timer=TIMER_V2))["ok"] is False  # the same timer: still no changes
    assert (await check(timer={**TIMER_V2, "variables": [{"name": "t", "ms": 1}]}))["ok"] is True
    assert (await check(timer=None))["ok"] is True  # timing switched off
    tools = {t.name: t for t in await mcp_client.list_tools()}
    assert "timer" not in tools["check_topic_version"].input_schema.get("required", [])
    with pytest.raises(ToolError, match="unknown variable 'u'"):
        await mcp_client.call_tool(
            "check_topic_version",
            {
                "ref": "intervals",
                "questions": [],
                "timer": {
                    "steps": [{"key": "a", "label": "A", "alerts": [{"key": "x", "label": "X", "at": "u"}]}]
                },
            },
        )


async def _stopped_run(mcp_client: Client[Any]) -> tuple[str, dict[str, Any]]:
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea"))["run"]["id"]
    stopped = await call(mcp_client, "run_action", run_id=run_id, action="stop")
    assert stopped["run"]["status"] == "stopped"
    return run_id, stopped


async def test_run_action_reopen_defaults_to_the_terminal(mcp_client: Client[Any]) -> None:
    run_id, stopped = await _stopped_run(mcp_client)
    terminal = stopped["run"]["state"]["terminal_id"]
    assert terminal == stopped["event"]["id"]
    reopened = await call(mcp_client, "run_action", run_id=run_id, action="reopen")
    assert (reopened["event"]["effect"], reopened["run"]["status"]) == ("applied", "running")
    assert reopened["run"]["events"][-1]["target"] == terminal
    assert reopened["run"]["ended_at"] is None
    # Running now: there is no terminal to reopen.
    with pytest.raises(ToolError, match="the run isn't stopped"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "reopen"})
    # Discard after a reopen reverts it: stopped again, the entry kept.
    reverted = await call(mcp_client, "run_action", run_id=run_id, action="discard")
    assert (reverted["run"]["status"], reverted["run"]["state"]["terminal_id"]) == ("stopped", terminal)
    assert reverted["run"]["events"][-2]["reason"] == "reverted"


async def test_run_action_reopen_with_an_explicit_target(mcp_client: Client[Any]) -> None:
    run_id, stopped = await _stopped_run(mcp_client)
    start = stopped["run"]["events"][0]["id"]
    again = await call(mcp_client, "run_action", run_id=run_id, action="stop")  # void: already closed
    for target, reason in ((start, "no_target"), (again["event"]["id"], "not_stopped")):
        void = await call(mcp_client, "run_action", run_id=run_id, action="reopen", target=target)
        assert (void["event"]["effect"], void["event"]["reason"]) == ("void", reason)
    applied = await call(
        mcp_client, "run_action", run_id=run_id, action="reopen", target=stopped["event"]["id"]
    )
    assert (applied["event"]["effect"], applied["run"]["events"][-1]["target"]) == (
        "applied",
        stopped["event"]["id"],
    )


async def test_run_action_remove_requires_a_target(mcp_client: Client[Any]) -> None:
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea"))["run"]["id"]
    pause = await call(mcp_client, "run_action", run_id=run_id, action="pause")
    await call(mcp_client, "run_action", run_id=run_id, action="resume")
    with pytest.raises(ToolError, match="target"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "remove"})
    removed = await call(
        mcp_client, "run_action", run_id=run_id, action="remove", target=pause["event"]["id"]
    )
    assert removed["event"]["effect"] == "applied"
    assert removed["run"]["state"]["pauses"] == []
    by_id = {e["id"]: e for e in removed["run"]["events"]}
    assert by_id[pause["event"]["id"]]["reason"] == "deleted"
    # A lap removed from the stopped run's entry is a late merge.
    lap = await call(mcp_client, "run_action", run_id=run_id, action="lap")
    stopped = await call(mcp_client, "run_action", run_id=run_id, action="stop")
    assert [s["kind"] for s in stopped["entry"]["timing"]["segments"]] == ["lap", "lap"]
    late = await call(mcp_client, "run_action", run_id=run_id, action="remove", target=lap["event"]["id"])
    assert late["event"]["effect"] == "applied"
    assert late["entry"]["revision"] == stopped["entry"]["revision"] + 1
    assert [s["kind"] for s in late["entry"]["timing"]["segments"]] == ["lap"]
    # Only a reopen or a remove names a target.
    with pytest.raises(ToolError, match="target"):
        await mcp_client.call_tool(
            "run_action", {"run_id": run_id, "action": "stop", "target": pause["event"]["id"]}
        )


async def test_get_run(mcp_client: Client[Any]) -> None:
    run_id, stopped = await _stopped_run(mcp_client)
    run = await call(mcp_client, "get_run", run_id=run_id)
    assert run == stopped["run"]
    assert run["state"]["terminal_id"] == stopped["event"]["id"]
    with pytest.raises(ToolError, match="not found"):
        await mcp_client.call_tool("get_run", {"run_id": "0a000000-0000-4000-8000-00000000ffff"})


@pytest.mark.usefixtures("may_day")
async def test_run_action_move(mcp_client: Client[Any]) -> None:
    """lap-move.md §3.4: `move` needs `target` and `to`; `at` defaults to now. It retimes a lap live,
    is void out of its window, and on a stopped run is a late merge that keeps `edited` false."""
    await call(mcp_client, "create_topic", name="Tea", questions=[], timer={"steps": []})
    run_id = (await call(mcp_client, "start_run", ref="tea", at="2026-05-01T08:00:00Z"))["run"]["id"]
    lap = await call(mcp_client, "run_action", run_id=run_id, action="lap", at="2026-05-01T08:10:00Z")
    lap_id = lap["event"]["id"]
    await call(mcp_client, "run_action", run_id=run_id, action="lap", at="2026-05-01T08:20:00Z")
    for missing in ("target", "to"):
        args = {"run_id": run_id, "action": "move", "target": lap_id, "to": "2026-05-01T08:05:00Z"}
        del args[missing]
        with pytest.raises(ToolError, match=missing):
            await mcp_client.call_tool("run_action", args)
    for extra in ({}, {"at": "2026-05-01T08:30:00Z"}):  # also on the backdated path
        with pytest.raises(ToolError, match="only a move carries `to`"):
            await mcp_client.call_tool(
                "run_action", {"run_id": run_id, "action": "lap", "to": "2026-05-01T08:05:00Z", **extra}
            )
    moved = await call(
        mcp_client, "run_action", run_id=run_id, action="move", target=lap_id, to="2026-05-01T08:05:00.0009Z"
    )
    assert moved["event"]["effect"] == "applied"
    event = moved["run"]["events"][-1]
    assert (event["type"], event["target"], event["to"], event["at"]) == (
        "move",
        lap_id,
        "2026-05-01T08:05:00Z",
        "2026-05-01T12:00:00Z",  # `at` defaults to now
    )
    segments = moved["run"]["state"]["segments"]
    assert [(s["started_at"], s["ended_at"]) for s in segments] == [
        ("2026-05-01T08:00:00Z", "2026-05-01T08:05:00Z"),
        ("2026-05-01T08:05:00Z", "2026-05-01T08:20:00Z"),
    ]
    void = await call(
        mcp_client, "run_action", run_id=run_id, action="move", target=lap_id, to="2026-05-01T08:25:00Z"
    )
    assert (void["event"]["effect"], void["event"]["reason"]) == ("void", "out_of_range")
    stopped = await call(mcp_client, "run_action", run_id=run_id, action="stop")
    late = await call(
        mcp_client, "run_action", run_id=run_id, action="move", target=lap_id, to="2026-05-01T08:15:00Z"
    )
    assert late["event"]["effect"] == "applied"
    assert late["entry"]["revision"] == stopped["entry"]["revision"] + 1
    assert (late["run"]["edited"], late["entry"]["timing"]["edited"]) == (False, False)
    assert late["entry"]["timing"]["segments"][0]["ended_at"] == "2026-05-01T08:15:00Z"


def test_instructions_cover_timers_v2() -> None:
    from app.mcp_server import INSTRUCTIONS

    text = " ".join(INSTRUCTIONS.split())
    for phrase in (
        "`run_action` reopen",
        "`run_action` remove",
        "`run_action` move with a lap, next, pause or resume event id and `to` retimes that boundary "
        "between its neighbours; labels don't change; a move into or across a stopped gap is void "
        "`out_of_range`",
        "`get_run` any run",
        "laps: [{key, label, alerts}]",
        "variables: [{name, ms}]",
        "the server fills `at_ms`",
    ):
        assert phrase in text, phrase


async def test_run_action_reopen_without_a_target_on_a_state_stored_before_fold_v4(
    mcp_client: Client[Any],
) -> None:
    """M1-REVIEW P3-5: a run stopped before ``terminal_id`` existed in its stored state. The tool
    leaves the target null and the server resolves it (``_terminal_stop``), as REST does."""
    run_id, stopped = await _stopped_run(mcp_client)
    async with get_sessionmaker()() as db:
        row = await db.get_one(Run, UUID(run_id))
        row.state = {k: v for k, v in row.state.items() if k != "terminal_id"}
        await db.commit()
    reopened = await call(mcp_client, "run_action", run_id=run_id, action="reopen")
    assert (reopened["event"]["effect"], reopened["run"]["status"]) == ("applied", "running")
    assert reopened["run"]["events"][-1]["target"] == stopped["event"]["id"]


# T2-M3: topic appearance through MCP (docs/specs/appearance.md §9)


async def test_topic_appearance_params(mcp_client: Client[Any]) -> None:
    t = await call(
        mcp_client, "create_topic", name="Water", questions=[], color="teal", icon="💧", tags=[" Health "]
    )
    assert t["appearance"] == {"color": "teal", "icon": {"kind": "emoji", "value": "💧"}, "tags": ["Health"]}
    plain = await call(mcp_client, "create_topic", name="Plain", questions=[])
    assert plain["appearance"] == {"color": None, "icon": None, "tags": []}

    # Omitted params leave the appearance alone; a change bumps the revision.
    renamed = await call(mcp_client, "update_topic", ref="water", name="Water intake")
    assert renamed["appearance"] == t["appearance"]
    u = await call(mcp_client, "update_topic", ref="water", color="blue", icon="☺")
    assert u["appearance"]["color"] == "blue"
    assert u["appearance"]["icon"] == {"kind": "emoji", "value": "☺️"}
    assert u["revision"] == renamed["revision"] + 1
    u = await call(mcp_client, "update_topic", ref="water", clear_color=True, clear_icon=True, tags=[])
    assert u["appearance"] == {"color": None, "icon": None, "tags": []}

    await call(mcp_client, "update_topic", ref="plain", tags=["Health"])
    listed = await call(mcp_client, "list_topics", tag="Health", sort="name")
    assert [i["slug"] for i in listed["items"]] == ["plain"]
    assert (await call(mcp_client, "list_topics", tag="health"))["items"] == []


async def test_topic_appearance_errors_are_described(mcp_client: Client[Any]) -> None:
    with pytest.raises(ToolError, match=r"appearance\.icon\.value: must be an emoji, not text"):
        await mcp_client.call_tool("create_topic", {"name": "Water", "questions": [], "icon": "x"})
    await call(mcp_client, "create_topic", name="Water", questions=[])
    with pytest.raises(ToolError, match=r"appearance\.icon\.value: must be a single emoji"):
        await mcp_client.call_tool("update_topic", {"ref": "water", "icon": "🚬🚬"})
    with pytest.raises(ToolError, match=r"appearance\.tags\.1: duplicate tag 'GYM'"):
        await mcp_client.call_tool("update_topic", {"ref": "water", "tags": ["gym", "GYM"]})
    with pytest.raises(ToolError):
        await mcp_client.call_tool("update_topic", {"ref": "water", "color": "mauve"})
    assert (await call(mcp_client, "get_topic", ref="water"))["revision"] == 1  # nothing was written


async def test_instructions_name_the_colours() -> None:
    assert mcp.instructions is not None
    assert (
        "red, orange, amber, yellow, lime, green, teal, cyan, blue, indigo, violet, pink" in mcp.instructions
    )


# end T2-M3


# --- feedback (docs/specs/feedback.md §10) ---------------------------------------------


async def _seed_feedback(on: AscOn) -> dict[str, str]:
    from app.services.feedback.sources.testflight.ingest import ingest

    fake = on.fake
    fake.images[f"{CDN}/p.png"] = png_bytes()
    fake.images[f"{CDN}/h.heic"] = HEIC
    fake.add(
        submission(
            "screenshot",
            "S1",
            "2026-12-01T10:00:00Z",
            comment="Look",
            images=[f"{CDN}/p.png", f"{CDN}/h.heic"],
        )
    )
    fake.add(submission("crash", "C1", "2026-11-01T10:00:00Z", comment="Boom"))
    ids = {}
    for kind, asc_id in (("screenshot", "S1"), ("crash", "C1")):
        outcome = await ingest(get_sessionmaker(), on.client, kind, asc_id)  # type: ignore[arg-type]
        ids[asc_id] = str(outcome.feedback_id)
    return ids


async def test_feedback_tools_have_typed_output(mcp_client: Client[Any]) -> None:
    tools = {t.name: t for t in await mcp_client.list_tools()}
    assert "items" in (tools["list_feedback"].output_schema or {})["properties"]
    assert "summary" in (tools["get_feedback"].output_schema or {})["properties"]
    assert "triage" in (tools["update_feedback"].output_schema or {})["properties"]
    assert "never on your own" in (tools["update_feedback"].description or "")


async def test_list_feedback_basics_and_include(mcp_client: Client[Any], fake_asc: AscOn) -> None:
    ids = await _seed_feedback(fake_asc)
    result = await mcp_client.call_tool("list_feedback", {})
    page = result.structured_content
    assert page is not None
    assert [i["id"] for i in page["items"]] == [ids["S1"], ids["C1"]]
    assert page["items"][0]["device"] is None
    assert [c.type for c in result.content] == ["text"]  # no images without screenshots
    result = await mcp_client.call_tool("list_feedback", {"include": ["device"], "kind": "crash"})
    assert result.structured_content is not None
    assert result.structured_content["items"][0]["device"]["model"] == "iPhone17_2"


async def test_get_feedback_attaches_images(mcp_client: Client[Any], fake_asc: AscOn) -> None:
    ids = await _seed_feedback(fake_asc)
    result = await mcp_client.call_tool("get_feedback", {"feedback_id": ids["S1"], "include": ["all"]})
    assert result.structured_content is not None
    assert result.structured_content["comment"] == {"text": "Look"}
    kinds = [c.type for c in result.content]
    assert kinds == ["text", "text", "image", "text"]
    assert result.content[1].text == f"feedback {ids['S1']} screenshot 0 (1320\u00d72868)"  # type: ignore[union-attr]
    assert result.content[2].mime_type == "image/png"  # type: ignore[union-attr]
    heic = result.content[3].text  # type: ignore[union-attr]
    assert heic.endswith(f"not attached (heic): GET /api/v1/feedback/{ids['S1']}/screenshots/1")


async def test_list_feedback_limit_with_screenshots(mcp_client: Client[Any], fake_asc: AscOn) -> None:
    with pytest.raises(ToolError, match="at most 10"):
        await mcp_client.call_tool("list_feedback", {"include": ["screenshots"], "limit": 11})
    result = await mcp_client.call_tool("list_feedback", {"include": ["all"]})
    assert not result.is_error


async def test_update_feedback_clears(mcp_client: Client[Any], fake_asc: AscOn) -> None:
    ids = await _seed_feedback(fake_asc)
    out = await call(
        mcp_client,
        "update_feedback",
        feedback_id=ids["C1"],
        status="triaged",
        note="n",
        issue_url="https://x.test/1",
    )
    assert out["triage"]["note"] == "n"
    assert out["status"] == "triaged"
    out = await call(
        mcp_client, "update_feedback", feedback_id=ids["C1"], clear_note=True, clear_issue_url=True
    )
    assert (out["triage"]["note"], out["triage"]["issue_url"], out["status"]) == (None, None, "triaged")
    with pytest.raises(ToolError, match="not both"):
        await mcp_client.call_tool(
            "update_feedback", {"feedback_id": ids["C1"], "note": "x", "clear_note": True}
        )
    with pytest.raises(ToolError, match="not found"):
        await mcp_client.call_tool("get_feedback", {"feedback_id": "00000000-0000-4000-8000-000000000000"})


def test_instructions_mention_feedback() -> None:
    from app.mcp_server import INSTRUCTIONS

    assert "list_feedback" in INSTRUCTIONS
    assert "issue_url" in INSTRUCTIONS


async def test_list_feedback_source_filter(mcp_client: Client[Any], fake_asc: AscOn) -> None:
    await _seed_feedback(fake_asc)
    page = await call(mcp_client, "list_feedback", source="testflight")
    assert [i["source"] for i in page["items"]] == ["testflight", "testflight"]
    with pytest.raises(ToolError):
        await mcp_client.call_tool("list_feedback", {"source": "playstore"})


# --- the run epic (docs/specs/run-epic.md §1.2 to §1.7) ------------------------------------------

SMOKE_TIMER = {
    "steps": [],
    "laps": [
        {"key": "inhale", "label": "Inhale", "target_ms": 120_000},
        {"key": "hold", "label": "Hold"},
        {"key": "exhale", "label": "Exhale"},
        {"key": "rest", "label": "Rest"},
    ],
    "auto_end_ms": 300_000,
    "run_noun": "Bowl",
}


@pytest.mark.usefixtures("may_day")
async def test_run_action_mark_exclude_typed_lap(mcp_client: Client[Any]) -> None:
    """A lap names its type (also with an earlier `at`), a mark has a label, and exclude flags the
    lap its target opened; `lap_type`, `label`, `excluded` and `gap` are refused on other actions."""
    topic = await call(mcp_client, "create_topic", name="Smoke", questions=[], timer=SMOKE_TIMER)
    timer = topic["timer"]  # the timer fields go through create_topic
    assert (timer["auto_end_ms"], timer["run_noun"], timer["laps"][0]["target_ms"]) == (
        300_000,
        "Bowl",
        120_000,
    )
    run_id = (await call(mcp_client, "start_run", ref="smoke", at="2026-05-01T08:00:00Z"))["run"]["id"]

    async def act(action: str, **args: Any) -> dict[str, Any]:
        return await call(mcp_client, "run_action", run_id=run_id, action=action, **args)

    rest = await act("lap", lap_type="rest", at="2026-05-01T08:01:00Z")  # backdated: skips Hold, Exhale
    assert (rest["event"]["effect"], rest["run"]["events"][-1]["lap_type"]) == ("applied", "rest")
    assert rest["run"]["state"]["open"]["label"] == "Rest 1"
    inhale = await act("lap", lap_type="inhale")  # now
    assert inhale["run"]["state"]["open"]["label"] == "Inhale 2"
    with pytest.raises(ToolError, match="lap_type"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "lap", "lap_type": "nope"})
    for action, extra in (
        ("pause", {"lap_type": "rest"}),
        ("pause", {"lap_type": "rest", "at": "2026-05-01T08:02:00Z"}),  # the backdated path too
        ("lap", {"label": "x"}),
        ("lap", {"excluded": True}),
        ("stop", {"gap": "active"}),
    ):
        with pytest.raises(ToolError, match=next(iter(extra))):
            await mcp_client.call_tool("run_action", {"run_id": run_id, "action": action, **extra})

    mark = await act("mark", label="cough", at="2026-05-01T08:00:30Z")
    assert mark["event"]["effect"] == "applied"
    assert [(m["at"], m["label"], m["kind"]) for m in mark["run"]["state"]["marks"]] == [
        ("2026-05-01T08:00:30Z", "cough", "mark")
    ]
    plain = await act("mark")
    assert (plain["event"]["effect"], len(plain["run"]["state"]["marks"])) == ("applied", 2)
    removed = await act("remove", target=plain["event"]["id"])
    assert len(removed["run"]["state"]["marks"]) == 1

    with pytest.raises(ToolError, match="excluded"):
        await mcp_client.call_tool(
            "run_action", {"run_id": run_id, "action": "exclude", "target": rest["event"]["id"]}
        )
    with pytest.raises(ToolError, match="target"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "exclude", "excluded": True})
    flagged = await act("exclude", target=rest["event"]["id"], excluded=True)
    assert flagged["event"]["effect"] == "applied"
    assert [s["excluded"] for s in flagged["run"]["state"]["segments"]] == [False, True]
    first = await act("exclude", target=run_id, excluded=True)  # the run id: the first lap
    assert [s["excluded"] for s in first["run"]["state"]["segments"]] == [True, True]
    cleared = await act("exclude", target=run_id, excluded=False)
    assert [s["excluded"] for s in cleared["run"]["state"]["segments"]] == [False, True]

    stopped = await act("stop")
    timing = stopped["entry"]["timing"]
    assert [(s["label"], s["excluded"]) for s in timing["segments"]] == [
        ("Inhale 1", False),
        ("Rest 1", True),
        ("Inhale 2", False),
    ]
    assert [m["label"] for m in timing["marks"]] == ["cough"]


@pytest.mark.usefixtures("may_day")
async def test_run_action_reopen_takes_gap(mcp_client: Client[Any]) -> None:
    """§1.6: reopen with `gap` "active" makes no pause; without it the gap is a pause."""
    await call(mcp_client, "create_topic", name="Smoke", questions=[], timer=SMOKE_TIMER)
    run_id = (await call(mcp_client, "start_run", ref="smoke", at="2026-05-01T08:00:00Z"))["run"]["id"]

    async def act(action: str, **args: Any) -> dict[str, Any]:
        return await call(mcp_client, "run_action", run_id=run_id, action=action, **args)

    await act("stop", at="2026-05-01T08:05:00Z")
    carried = await act("reopen", gap="active", at="2026-05-01T09:00:00Z")
    assert (carried["event"]["effect"], carried["run"]["events"][-1]["gap"]) == ("applied", "active")
    state = carried["run"]["state"]
    assert (state["pauses"], state["open"]["started_at"]) == ([], "2026-05-01T08:00:00Z")
    await act("stop", at="2026-05-01T09:10:00Z")
    resumed = await act("reopen", at="2026-05-01T10:00:00Z")
    assert resumed["run"]["events"][-1]["gap"] is None
    assert [(p["start"], p["end"]) for p in resumed["run"]["state"]["pauses"]] == [
        ("2026-05-01T09:10:00Z", "2026-05-01T10:00:00Z")
    ]
    with pytest.raises(ToolError, match="gap"):
        await mcp_client.call_tool("run_action", {"run_id": run_id, "action": "reopen", "gap": "later"})


async def test_update_entry_excluded(mcp_client: Client[Any]) -> None:
    """§1.4: `excluded` on record_entry and update_entry; list_entries filters on it; the flagged
    entry is counted and feeds no stat."""
    questions = [{"key": "n", "label": "Count", "type": "int"}]
    await call(mcp_client, "create_topic", name="Counts", questions=questions)
    good = await call(mcp_client, "record_entry", ref="counts", answers={"n": 2})
    bad = await call(mcp_client, "record_entry", ref="counts", answers={"n": 100}, excluded=True)
    assert (good["excluded"], bad["excluded"]) == (False, True)
    flagged = await call(mcp_client, "update_entry", entry_id=good["id"], excluded=True)
    assert (flagged["excluded"], flagged["revision"]) == (True, good["revision"] + 1)
    cleared = await call(mcp_client, "update_entry", entry_id=good["id"], excluded=False)
    assert cleared["excluded"] is False
    untouched = await call(mcp_client, "update_entry", entry_id=bad["id"], notes="typo")
    assert untouched["excluded"] is True  # left out: unchanged

    async def listed(**args: Any) -> list[str]:
        page = await call(mcp_client, "list_entries", ref="counts", **args)
        return sorted(e["id"] for e in page["items"])

    assert await listed() == sorted([good["id"], bad["id"]])
    assert await listed(excluded=True) == [bad["id"]]
    assert await listed(excluded=False) == [good["id"]]
    stats = await call(mcp_client, "topic_stats", ref="counts")
    assert (stats["entry_count"], stats["questions"][0]["count"], stats["questions"][0]["max"]) == (2, 1, 2.0)


async def test_publish_takes_the_timer_fields(mcp_client: Client[Any]) -> None:
    """§1.6, §1.7: `auto_end_ms`, `run_noun` and a lap type's `target_ms` through the version tools."""
    await call(mcp_client, "create_topic", name="Smoke", questions=[], timer={"steps": []})
    report = await call(mcp_client, "check_topic_version", ref="smoke", questions=[], timer=SMOKE_TIMER)
    assert report["compatible"] is True
    published = await call(
        mcp_client, "publish_topic_version", ref="smoke", questions=[], base_version=1, timer=SMOKE_TIMER
    )
    assert published["timer"] == normal_timer(SMOKE_TIMER)
    with pytest.raises(ToolError, match="auto_end_ms"):
        await mcp_client.call_tool(
            "publish_topic_version",
            {"ref": "smoke", "questions": [], "base_version": 2, "timer": {**SMOKE_TIMER, "auto_end_ms": 1}},
        )


def test_instructions_cover_the_run_epic() -> None:
    from app.mcp_server import INSTRUCTIONS

    text = " ".join(INSTRUCTIONS.split())
    for phrase in (
        "A lap may name its lap type (`lap_type`); without one the types rotate",
        "a cycle starts at each lap of the first type",
        '`run_noun` renames "run" for the topic',
        "`auto_end_ms` ends a run left on one stage that long with no tap (never while paused)",
        'with `gap` "active"',
        "A move may also target the run's start (the run id), its terminal stop or a mark",
        "`run_action` mark adds a time marker at `at`, with an optional `label`",
        "`run_action` exclude flags one lap or step of a run",
        "are left out of every average, sum, summary and target",
        "`list_entries` with `excluded` true or false",
    ):
        assert phrase in text, phrase
