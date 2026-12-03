"""``scripts/asc_webhook.py`` against the fake App Store Connect (docs/specs/feedback.md §13.4)."""

from __future__ import annotations

import json
import re
from typing import Any

import pytest

from scripts import asc_webhook
from tests.conftest import AscOn
from tests.fake_asc import WEBHOOK_SECRET

URL = "https://quickr.example.com/api/v1/webhooks/app-store-connect"


async def cli(capsys: pytest.CaptureFixture[str], *argv: str) -> tuple[int, dict[str, Any]]:
    code = await asc_webhook.main(list(argv))
    out = capsys.readouterr().out
    assert WEBHOOK_SECRET not in out
    return code, json.loads(out)


@pytest.fixture
def keep_client_open(fake_asc: AscOn, monkeypatch: pytest.MonkeyPatch) -> AscOn:
    async def noop() -> None:
        return None

    monkeypatch.setattr(fake_asc.client, "aclose", noop)  # the script closes it; tests run several
    return fake_asc


async def test_ensure_ping_deliveries(keep_client_open: AscOn, capsys: pytest.CaptureFixture[str]) -> None:
    fake = keep_client_open.fake
    assert await cli(capsys, "status") == (0, {"webhooks": []})
    assert await cli(capsys, "ping", "--url", URL) == (2, {"error": f"no webhook has the url {URL}"})
    code, out = await cli(capsys, "ensure", "--url", URL)
    assert (code, out["action"]) == (0, "created")
    created = json.loads(fake.api_requests("/v1/webhooks")[-1].content)
    assert created["data"]["attributes"]["secret"] == WEBHOOK_SECRET
    assert created["data"]["relationships"]["app"]["data"]["id"] == "6825448752"
    assert (await cli(capsys, "ensure", "--url", URL))[1]["action"] == "unchanged"
    fake.webhooks[0]["attributes"]["enabled"] = False
    assert (await cli(capsys, "ensure", "--url", URL))[1]["action"] == "updated"
    assert (await cli(capsys, "ensure", "--url", URL, "--rotate-secret"))[1]["action"] == "updated"
    code, out = await cli(capsys, "ping", "--url", URL)
    assert (code, out["ping_id"]) == (0, "ping1")
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", out["sent_after"])
    fake.deliveries = {
        "data": [
            {
                "id": "d1",
                "attributes": {
                    "deliveryState": "SUCCEEDED",
                    "response": {"httpStatusCode": 200},
                    "sentDate": "2026-12-03T10:00:00Z",
                    "redelivery": False,
                },
                "relationships": {"event": {"data": {"type": "webhookEvents", "id": "e1"}}},
            }
        ],
        "included": [
            {
                "type": "webhookEvents",
                "id": "e1",
                "attributes": {
                    "eventType": "WEBHOOK_PING",
                    "ping": True,
                    "payload": '{"data":{"type":"webhookPingCreated"}}',
                },
            }
        ],
    }
    code, out = await cli(capsys, "deliveries", "--url", URL, "--since", "2026-12-03T00:00:00Z")
    assert out["deliveries"] == [
        {
            "id": "d1",
            "deliveryState": "SUCCEEDED",
            "response": {"httpStatusCode": 200},
            "errorMessage": None,
            "sentDate": "2026-12-03T10:00:00Z",
            "redelivery": False,
            "event": {"id": "e1", "eventType": "WEBHOOK_PING", "ping": True},
            "payload_type": "webhookPingCreated",
        }
    ]
    assert fake.api_requests("deliveries")[-1].url.params["filter[createdDateGreaterThanOrEqualTo]"] == (
        "2026-12-03T00:00:00Z"
    )
    fake.webhooks.append({"id": "wh9", "attributes": {"url": URL}})
    assert (await cli(capsys, "ping", "--url", URL))[0] == 2  # two match
