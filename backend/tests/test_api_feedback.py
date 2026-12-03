"""The feedback REST API (docs/specs/feedback.md §9)."""

from __future__ import annotations

import hashlib
import re
from collections.abc import Iterator
from typing import Any

import httpx
import pytest
from sqlalchemy import event, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.db import get_engine, get_sessionmaker
from app.models import Feedback
from app.services.feed import feed_identity
from app.services.feedback.queries import encode_cursor
from app.services.feedback.sources.testflight.ingest import ingest
from tests.conftest import AscOn
from tests.fake_asc import CDN, HEIC, fixture, jpeg_bytes, png_bytes, submission

GROUPS = (
    "comment",
    "device",
    "build",
    "reporter",
    "triage",
    "screenshots",
    "crash_log",
    "ingest",
    "source_data",
)


async def seed(on: AscOn, kind: str, asc_id: str, created: str, **kw: Any) -> str:
    on.fake.add(submission(kind, asc_id, created, **kw))
    outcome = await ingest(get_sessionmaker(), on.client, kind, asc_id)  # type: ignore[arg-type]
    assert outcome.feedback_id is not None
    return str(outcome.feedback_id)


@pytest.fixture
async def two(fake_asc: AscOn) -> dict[str, str]:
    """A screenshot (two images, the second unavailable) and an older crash with its log."""
    fake = fake_asc.fake
    fake.crash_logs["C1"] = "Thread 0 Crashed\n"
    crash = await seed(fake_asc, "crash", "C1", "2026-11-01T10:00:00Z", comment="It crashed")
    ok, bad = f"{CDN}/ok.png", f"{CDN}/bad.png"
    fake.images[bad] = b"<html>"
    shot = await seed(
        fake_asc,
        "screenshot",
        "S1",
        "2026-12-01T10:00:00Z",
        comment="\n  First line  \nsecond",
        images=[ok, bad],
    )
    return {"shot": shot, "crash": crash}


async def test_default_list_is_basics(client: httpx.AsyncClient, two: dict[str, str]) -> None:
    r = await client.get("/feedback")
    assert r.status_code == 200
    body = r.json()
    assert body["next_cursor"] is None
    first, second = body["items"]
    assert first["id"] == two["shot"]
    assert (first["kind"], first["status"], first["summary"]) == ("screenshot", "new", "First line")
    assert second["summary"] == "It crashed"
    for item in body["items"]:
        assert all(item[g] is None for g in GROUPS)
        assert set(item) == {"id", "source", "kind", "submitted_at", "status", "summary", *GROUPS}


@pytest.mark.parametrize("group", GROUPS)
async def test_each_group_alone(client: httpx.AsyncClient, two: dict[str, str], group: str) -> None:
    item = (await client.get(f"/feedback/{two['shot']}", params={"include": group})).json()
    assert item[group] is not None
    assert all(item[g] is None for g in GROUPS if g != group)


async def test_all_and_groups(client: httpx.AsyncClient, two: dict[str, str]) -> None:
    shot = (await client.get(f"/feedback/{two['shot']}", params={"include": "all"})).json()
    assert shot["source_data"] is None
    assert shot["comment"] == {"text": "\n  First line  \nsecond"}  # kept exactly as stored
    assert shot["build"] == {
        "app_version": "0.4.5",
        "build_number": "20261021.194105",
        "bundle_id": "com.bahumia.quickr",
    }
    assert shot["reporter"] == {"email": "tester@example.com", "first_name": "Test", "last_name": "Tester"}
    assert shot["device"]["model"] == "iPhone17_2"
    assert shot["triage"]["note"] is None
    assert shot["crash_log"] == {"text": None, "truncated": False}
    assert shot["ingest"]["source_id"] == "S1"
    assert shot["ingest"]["ingest_state"] == "complete"
    ok, bad = shot["screenshots"]
    assert ok == {
        "index": 0,
        "available": True,
        "url": f"/api/v1/feedback/{two['shot']}/screenshots/0",
        "width": 1320,
        "height": 2868,
        "content_type": "image/png",
        "byte_size": len(png_bytes()),
        "error": None,
    }
    assert (bad["available"], bad["url"], bad["error"]) == (False, None, "unsupported_type")
    crash = (await client.get(f"/feedback/{two['crash']}", params=[("include", "all")])).json()
    assert crash["crash_log"] == {"text": "Thread 0 Crashed\n", "truncated": False}
    assert crash["screenshots"] == []


async def test_unknown_include_is_422(client: httpx.AsyncClient, two: dict[str, str]) -> None:
    r = await client.get("/feedback", params=[("include", "device"), ("include", "bogus")])
    assert r.status_code == 422
    assert r.json()["errors"][0]["loc"] == ["query", "include", 1]


async def test_filters(client: httpx.AsyncClient, two: dict[str, str]) -> None:
    async def ids(params: Any) -> list[str]:
        r = await client.get("/feedback", params=params)
        assert r.status_code == 200, r.text
        return [i["id"] for i in r.json()["items"]]

    assert await ids({"kind": "crash"}) == [two["crash"]]
    assert await ids({"build": "20261021.194105"}) == [two["shot"], two["crash"]]
    assert await ids({"build": "nope"}) == []
    assert await ids({"since": "2026-11-15T00:00:00Z"}) == [two["shot"]]
    await client.patch(f"/feedback/{two['crash']}", json={"status": "done"})
    assert await ids([("status", "done")]) == [two["crash"]]
    assert await ids([("status", "new"), ("status", "done")]) == [two["shot"], two["crash"]]
    assert (await client.get("/feedback", params={"since": "2026-11-15T00:00:00"})).status_code == 422


async def test_cursor_pages(client: httpx.AsyncClient, fake_asc: AscOn) -> None:
    ids = [await seed(fake_asc, "crash", f"C{i}", f"2026-11-0{i}T10:00:00Z") for i in range(1, 6)]
    newest_first = ids[::-1]
    page1 = (await client.get("/feedback", params={"limit": 2})).json()
    assert [i["id"] for i in page1["items"]] == newest_first[:2]
    # A newer item arrives at the head between pages: no repeat, no skip.
    await seed(fake_asc, "crash", "C9", "2026-11-09T10:00:00Z")
    page2 = (await client.get("/feedback", params={"limit": 2, "cursor": page1["next_cursor"]})).json()
    assert [i["id"] for i in page2["items"]] == newest_first[2:4]
    page3 = (await client.get("/feedback", params={"limit": 2, "cursor": page2["next_cursor"]})).json()
    assert [i["id"] for i in page3["items"]] == newest_first[4:]
    assert page3["next_cursor"] is None


@pytest.mark.parametrize("cursor", ["%%%", "bm9wZQ", encode_cursor.__name__])
async def test_bad_cursor(client: httpx.AsyncClient, cursor: str) -> None:
    r = await client.get("/feedback", params={"cursor": cursor})
    assert r.status_code == 422
    assert r.json()["errors"][0]["loc"] == ["query", "cursor"]


async def test_get_404(client: httpx.AsyncClient, db: AsyncSession) -> None:
    r = await client.get("/feedback/00000000-0000-4000-8000-000000000000")
    assert r.status_code == 404
    assert r.json()["code"] == "not_found"


async def test_patch(client: httpx.AsyncClient, two: dict[str, str], db: AsyncSession) -> None:
    url = f"/feedback/{two['shot']}"
    r = await client.patch(url, json={"status": "triaged", "note": "  look at this  "})
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "triaged"
    assert body["triage"]["note"] == "look at this"
    assert body["triage"]["issue_url"] is None
    assert body["device"] is None
    stamp = body["triage"]["updated_at"]
    # {} and unchanged values change nothing, updated_at included.
    assert (await client.patch(url, json={})).json()["triage"]["updated_at"] == stamp
    assert (await client.patch(url, json={"status": "triaged"})).json()["triage"]["updated_at"] == stamp
    r = await client.patch(url, json={"issue_url": "https://github.com/x/y/issues/1"})
    assert r.json()["triage"]["issue_url"] == "https://github.com/x/y/issues/1"
    assert r.json()["triage"]["updated_at"] != stamp
    r = await client.patch(url, json={"note": "", "issue_url": None})
    assert (r.json()["triage"]["note"], r.json()["triage"]["issue_url"]) == (None, None)
    assert r.json()["status"] == "triaged"  # absent: unchanged


@pytest.mark.parametrize(
    ("body", "loc"),
    [
        ({"status": None}, ["body", "status"]),
        ({"status": "closed"}, ["body", "status"]),
        ({"issue_url": "ftp://x"}, ["body", "issue_url"]),
        ({"issue_url": "https://a b"}, ["body", "issue_url"]),
        ({"note": "x" * 4001}, ["body", "note"]),
        ({"extra": 1}, ["body", "extra"]),
    ],
)
async def test_patch_422(client: httpx.AsyncClient, two: dict[str, str], body: Any, loc: list[Any]) -> None:
    r = await client.patch(f"/feedback/{two['shot']}", json=body)
    assert r.status_code == 422
    assert r.json()["errors"][0]["loc"] == loc


async def test_patch_404_and_precondition(
    client: httpx.AsyncClient, two: dict[str, str], db: AsyncSession
) -> None:
    r = await client.patch("/feedback/00000000-0000-4000-8000-000000000000", json={"status": "done"})
    assert r.status_code == 404
    r = await client.patch(
        f"/feedback/{two['shot']}", json={"status": "done"}, headers={"X-QuickR-Expect-Server-Id": "nope"}
    )
    assert r.status_code == 409
    assert r.json()["code"] == "server_mismatch"
    identity = await feed_identity(db)
    r = await client.patch(
        f"/feedback/{two['shot']}",
        json={"status": "done"},
        headers={"X-QuickR-Expect-Server-Id": identity.server_id},
    )
    assert r.status_code == 200


async def test_screenshot_bytes(client: httpx.AsyncClient, two: dict[str, str]) -> None:
    url = f"/feedback/{two['shot']}/screenshots/0"
    r = await client.get(url)
    assert r.status_code == 200
    assert r.content == png_bytes()
    etag = f'"{hashlib.sha256(png_bytes()).hexdigest()}"'
    assert r.headers["content-type"] == "image/png"
    assert r.headers["content-length"] == str(len(png_bytes()))
    assert r.headers["cache-control"] == "private, max-age=31536000, immutable"
    assert r.headers["etag"] == etag
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["content-security-policy"] == "default-src 'none'; sandbox"
    assert r.headers["content-disposition"] == f'inline; filename="feedback-{two["shot"]}-0.png"'
    cached = await client.get(url, headers={"If-None-Match": etag})
    assert cached.status_code == 304
    assert cached.content == b""
    assert cached.headers["etag"] == etag


@pytest.mark.parametrize(
    "path",
    ["{shot}/screenshots/1", "{shot}/screenshots/7", "00000000-0000-4000-8000-000000000000/screenshots/0"],
)
async def test_screenshot_404(client: httpx.AsyncClient, two: dict[str, str], path: str) -> None:
    r = await client.get("/feedback/" + path.format(shot=two["shot"]))
    assert r.status_code == 404
    assert r.json()["code"] == "not_found"
    assert r.headers["cache-control"] == "no-store"


async def test_heic_and_jpeg_types(client: httpx.AsyncClient, fake_asc: AscOn) -> None:
    fake_asc.fake.images[f"{CDN}/h.heic"] = HEIC
    fake_asc.fake.images[f"{CDN}/j.jpg"] = jpeg_bytes()
    fid = await seed(
        fake_asc, "screenshot", "SH", "2026-12-01T00:00:00Z", images=[f"{CDN}/h.heic", f"{CDN}/j.jpg"]
    )
    assert (await client.get(f"/feedback/{fid}/screenshots/0")).headers["content-type"] == "image/heic"
    assert (await client.get(f"/feedback/{fid}/screenshots/1")).headers["content-type"] == "image/jpeg"


@pytest.fixture
def statements() -> Iterator[list[str]]:
    seen: list[str] = []

    def record(_conn: Any, _cursor: Any, statement: str, *_: Any) -> None:
        seen.append(statement)

    engine = get_engine().sync_engine
    event.listen(engine, "before_cursor_execute", record)
    yield seen
    event.remove(engine, "before_cursor_execute", record)


async def test_reads_never_select_image_bytes(
    client: httpx.AsyncClient, two: dict[str, str], statements: list[str]
) -> None:
    await client.get("/feedback", params={"include": "all"})
    await client.get(f"/feedback/{two['shot']}", params=[("include", "all"), ("include", "source_data")])
    await client.patch(f"/feedback/{two['shot']}", json={"note": "n"})
    selects_data = re.compile(r"feedback_screenshots\.data(?!\s+IS NOT NULL)")
    assert statements
    assert not [s for s in statements if selects_data.search(s)]


async def test_source_data_is_returned_as_stored(
    client: httpx.AsyncClient, two: dict[str, str], db: AsyncSession
) -> None:
    await db.execute(update(Feedback).values(source_data={"resource": {"id": "S1"}, "included": []}))
    await db.commit()
    item = (await client.get(f"/feedback/{two['shot']}", params={"include": "source_data"})).json()
    assert item["source_data"] == {"resource": {"id": "S1"}, "included": []}


def test_fixture_ids_are_stable() -> None:
    assert fixture("webhook_ping.json")["data"]["type"] == "webhookPingCreated"


async def test_source_basics_and_filter(client: httpx.AsyncClient, two: dict[str, str]) -> None:
    items = (await client.get("/feedback", params={"source": "testflight"})).json()["items"]
    assert [i["source"] for i in items] == ["testflight", "testflight"]
    r = await client.get("/feedback", params={"source": "playstore"})
    assert r.status_code == 422
    assert r.json()["errors"][0]["loc"] == ["query", "source"]
