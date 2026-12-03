"""Register and check the App Store Connect webhook (docs/specs/feedback.md §13.4).

Uses the app's settings (``QUICKR_ASC_*``) and client. Prints one JSON object per command,
never the secret. Every command but ``status`` acts on the app's webhook whose ``url`` is
exactly ``--url``; none or several is an error (exit 2), except for ``ensure``, which creates it.

    python scripts/asc_webhook.py status
    python scripts/asc_webhook.py ensure --url URL [--rotate-secret]
    python scripts/asc_webhook.py ping --url URL
    python scripts/asc_webhook.py deliveries --url URL [--since TIME] [--limit N]
"""

from __future__ import annotations

import argparse
import asyncio
import json
import sys
from datetime import UTC, datetime
from typing import Any

from app.services.feedback.sources.testflight import asc
from app.services.feedback.sources.testflight.asc import AscClient, AscError

NAME = "trackR feedback"
EVENT_TYPES = ["BETA_FEEDBACK_SCREENSHOT_SUBMISSION_CREATED", "BETA_FEEDBACK_CRASH_SUBMISSION_CREATED"]


class UsageError(Exception):
    """Exit 2: a precondition the operator has to fix."""


def _attrs(item: dict[str, Any]) -> dict[str, Any]:
    attrs = item.get("attributes")
    return attrs if isinstance(attrs, dict) else {}


async def webhooks(client: AscClient) -> list[dict[str, Any]]:
    doc = await client.request("GET", f"/v1/apps/{client.config.app_id}/webhooks", params={"limit": "200"})
    data = (doc or {}).get("data")
    return [w for w in data if isinstance(w, dict)] if isinstance(data, list) else []


def describe(hook: dict[str, Any]) -> dict[str, Any]:
    a = _attrs(hook)
    return {
        "id": hook.get("id"),
        "url": a.get("url"),
        "enabled": a.get("enabled"),
        "eventTypes": a.get("eventTypes"),
    }


async def find(client: AscClient, url: str, *, allow_none: bool = False) -> dict[str, Any] | None:
    matches = [w for w in await webhooks(client) if _attrs(w).get("url") == url]
    if len(matches) > 1:
        raise UsageError(f"{len(matches)} webhooks have the url {url}")
    if not matches:
        if allow_none:
            return None
        raise UsageError(f"no webhook has the url {url}")
    return matches[0]


def secret(client: AscClient) -> str:
    if not client.config.webhook_secret:
        raise UsageError("QUICKR_ASC_WEBHOOK_SECRET is not set")
    return client.config.webhook_secret


async def status(client: AscClient, _args: argparse.Namespace) -> dict[str, Any]:
    return {"webhooks": [describe(w) for w in await webhooks(client)]}


async def ensure(client: AscClient, args: argparse.Namespace) -> dict[str, Any]:
    hook = await find(client, args.url, allow_none=True)
    if hook is None:
        body = {
            "data": {
                "type": "webhooks",
                "attributes": {
                    "name": NAME,
                    "url": args.url,
                    "enabled": True,
                    "eventTypes": EVENT_TYPES,
                    "secret": secret(client),
                },
                "relationships": {"app": {"data": {"type": "apps", "id": client.config.app_id}}},
            }
        }
        doc = await client.request("POST", "/v1/webhooks", json=body)
        return {"action": "created", "id": ((doc or {}).get("data") or {}).get("id")}
    a = _attrs(hook)
    changes: dict[str, Any] = {}
    if a.get("enabled") is not True:
        changes["enabled"] = True
    if sorted(a.get("eventTypes") or []) != sorted(EVENT_TYPES):
        changes["eventTypes"] = EVENT_TYPES
    if args.rotate_secret:
        changes["secret"] = secret(client)
    if not changes:
        return {"action": "unchanged", "id": hook["id"]}
    body = {"data": {"type": "webhooks", "id": hook["id"], "attributes": changes}}
    await client.request("PATCH", f"/v1/webhooks/{hook['id']}", json=body)
    return {"action": "updated", "id": hook["id"]}


async def ping(client: AscClient, args: argparse.Namespace) -> dict[str, Any]:
    hook = await find(client, args.url)
    assert hook is not None
    # Whole seconds, rounded down, as `docker compose logs --since` takes it.
    sent_after = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
    body = {
        "data": {
            "type": "webhookPings",
            "relationships": {"webhook": {"data": {"type": "webhooks", "id": hook["id"]}}},
        }
    }
    doc = await client.request("POST", "/v1/webhookPings", json=body)
    return {"ping_id": ((doc or {}).get("data") or {}).get("id"), "sent_after": sent_after}


def _payload_type(payload: Any) -> Any:
    if isinstance(payload, str):
        try:
            payload = json.loads(payload)
        except ValueError:
            return None
    data = payload.get("data") if isinstance(payload, dict) else None
    return data.get("type") if isinstance(data, dict) else None


async def deliveries(client: AscClient, args: argparse.Namespace) -> dict[str, Any]:
    hook = await find(client, args.url)
    assert hook is not None
    params = {
        "include": "event",
        "fields[webhookEvents]": "eventType,ping,payload,createdDate",
        "limit": str(args.limit),
    }
    if args.since:
        params["filter[createdDateGreaterThanOrEqualTo]"] = args.since
    doc = await client.request("GET", f"/v1/webhooks/{hook['id']}/deliveries", params=params) or {}
    events = {i.get("id"): _attrs(i) for i in doc.get("included") or [] if isinstance(i, dict)}
    out = []
    for item in doc.get("data") or []:
        a = _attrs(item)
        rel = ((item.get("relationships") or {}).get("event") or {}).get("data") or {}
        event = events.get(rel.get("id"), {})
        response: dict[str, Any] = a["response"] if isinstance(a.get("response"), dict) else {}
        out.append(
            {
                "id": item.get("id"),
                "deliveryState": a.get("deliveryState"),
                "response": {"httpStatusCode": response.get("httpStatusCode")},
                "errorMessage": a.get("errorMessage"),
                "sentDate": a.get("sentDate"),
                "redelivery": a.get("redelivery"),
                "event": {
                    "id": rel.get("id"),
                    "eventType": event.get("eventType"),
                    "ping": event.get("ping"),
                },
                "payload_type": _payload_type(event.get("payload")),
            }
        )
    return {"deliveries": out}


COMMANDS = {"status": status, "ensure": ensure, "ping": ping, "deliveries": deliveries}


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="command", required=True)
    sub.add_parser("status")
    for name in ("ensure", "ping", "deliveries"):
        s = sub.add_parser(name)
        s.add_argument("--url", required=True)
        if name == "ensure":
            s.add_argument("--rotate-secret", action="store_true")
        if name == "deliveries":
            s.add_argument("--since")
            s.add_argument("--limit", type=int, default=20)
    return p


async def main(argv: list[str]) -> int:
    args = parser().parse_args(argv)
    client = asc.get_client()
    if client is None:
        print(json.dumps({"error": "App Store Connect is not configured (QUICKR_ASC_*)"}))
        return 2
    try:
        result = await COMMANDS[args.command](client, args)
    except UsageError as exc:
        print(json.dumps({"error": str(exc)}))
        return 2
    except AscError as exc:
        print(json.dumps({"error": str(exc), "status": exc.status}))
        return 1
    finally:
        await client.aclose()
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main(sys.argv[1:])))
