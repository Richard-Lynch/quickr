"""The dev feedback seed stores its items through the ingest, and a second run changes nothing."""

from __future__ import annotations

import httpx

from tests.seed_feedback import seed


async def test_seed_feedback_is_idempotent(client: httpx.AsyncClient) -> None:
    first = await seed()
    assert len(first) == 5
    assert await seed() == first

    resp = await client.get("/feedback", params={"include": ["triage", "screenshots"]})
    assert resp.status_code == 200, resp.text
    page = resp.json()
    items = page["items"]
    assert [i["id"] for i in items] == [str(i) for i in first]
    assert [i["status"] for i in items] == ["new", "new", "triaged", "done", "new"]
    assert {i["source"] for i in items} == {"testflight"}
    assert items[0]["screenshots"][1]["error"] == "unsupported_type"
    assert items[2]["triage"]["issue_url"].startswith("https://")
    shot = await client.get(items[0]["screenshots"][0]["url"].removeprefix("/api/v1"))
    assert shot.status_code == 200
    assert shot.headers["content-type"] == "image/png"
