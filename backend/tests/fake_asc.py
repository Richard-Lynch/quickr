"""A fake App Store Connect and screenshot CDN: an ``AscClient`` over ``httpx.MockTransport``.

Serves submissions, list pages, crash logs and pre-release versions from ``tests/fixtures/asc``
(or what a test puts in), and images from a fake ``*.apple.com`` CDN. Every API request's JWT
is verified with the public key; a request that breaks a rule (a bad JWT, an ``Authorization``
header reaching the CDN) is recorded in ``violations``, which the fixture asserts empty.
"""

from __future__ import annotations

import copy
import json
import struct
import zlib
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import httpx
import jwt
from cryptography.hazmat.primitives.asymmetric import ec

from app.services.feedback.sources.testflight.asc import API_HOST, AscClient, AscConfig
from tests.fake_apns import new_key

FIXTURES = Path(__file__).parent / "fixtures" / "asc"
KEY_ID = "ASCKEY1234"
ISSUER_ID = "d667922c-0000-4000-8000-000000000000"
APP_ID = "6825448752"
WEBHOOK_SECRET = "test-webhook-secret"
CDN = "https://tf-feedback.itunes.apple.com"
API = f"https://{API_HOST}"


def fixture(name: str) -> dict[str, Any]:
    data: dict[str, Any] = json.loads((FIXTURES / name).read_text())
    return data


def png_bytes() -> bytes:
    """A real 2x2 RGB PNG."""

    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    raw = b"".join(b"\x00" + b"\xff\x00\x00" * 2 for _ in range(2))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


def jpeg_bytes() -> bytes:
    """JPEG-signed bytes (SOI, a JFIF APP0, EOI): enough for the signature check."""
    return b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"


HEIC = b"\x00\x00\x00\x18ftypheic\x00\x00\x00\x00mif1heic"
HTML = b"<!doctype html><script>alert(1)</script>"


def submission(
    kind: str,
    asc_id: str,
    created: str,
    *,
    comment: str | None = "Feedback",
    images: list[str] | None = None,
    build: bool = True,
    tester: bool = True,
) -> dict[str, Any]:
    """A GET-by-id document shaped like the fixtures, with another id, date and comment.
    ``images`` are the screenshot URLs (screenshot submissions; default: one PNG)."""
    doc = fixture("screenshot_submission.json" if kind == "screenshot" else "crash_submission.json")
    data = doc["data"]
    data["id"] = asc_id
    data["attributes"]["createdDate"] = created
    data["attributes"]["comment"] = comment
    if kind == "screenshot":
        urls = images if images is not None else [f"{CDN}/eimg/{asc_id}/0.png?sig=test"]
        data["attributes"]["screenshots"] = [
            {"url": u, "width": 1320, "height": 2868, "expirationDate": "2099-01-01T00:00:00Z"} for u in urls
        ]
    if not build:
        data["relationships"]["build"] = {"data": None}
        doc["included"] = [i for i in doc["included"] if i["type"] != "builds"]
    if not tester:
        data["relationships"].pop("tester")
        doc["included"] = [i for i in doc["included"] if i["type"] != "betaTesters"]
    return doc


@dataclass
class Rule:
    """Answer requests matching ``match`` with ``status`` (and ``body``) ``times`` times (None: always)."""

    match: Callable[[httpx.Request], bool]
    status: int
    body: Any = None
    headers: dict[str, str] = field(default_factory=dict)
    times: int | None = 1


@dataclass
class FakeAsc:
    key: ec.EllipticCurvePrivateKey
    pem: str
    submissions: dict[str, dict[str, Any]] = field(default_factory=dict)  # asc_id -> GET-by-id doc
    lists: dict[str, list[dict[str, Any]]] = field(default_factory=dict)  # resource type -> pages
    crash_logs: dict[str, str] = field(default_factory=dict)
    versions: dict[str, str] = field(default_factory=dict)  # build id -> marketing version
    images: dict[str, bytes] = field(default_factory=dict)  # URL without the query -> bytes
    redirects: dict[str, str] = field(default_factory=dict)  # URL without the query -> Location
    rules: list[Rule] = field(default_factory=list)
    requests: list[httpx.Request] = field(default_factory=list)
    violations: list[str] = field(default_factory=list)
    webhooks: list[dict[str, Any]] = field(default_factory=list)  # the app's webhook resources
    deliveries: dict[str, Any] = field(default_factory=dict)  # GET /v1/webhooks/{id}/deliveries answer
    reject_include_by_id: bool = False
    now: float | None = None

    @classmethod
    def create(cls) -> FakeAsc:
        key, pem = new_key()
        fake = cls(key=key, pem=pem)
        fake.versions["805114c2-ebdb-4656-9069-2ba424ae0a94"] = "0.4.5"
        return fake

    def config(self, *, secret: str | None = WEBHOOK_SECRET) -> AscConfig:
        return AscConfig(
            key_id=KEY_ID, issuer_id=ISSUER_ID, pem=self.pem, app_id=APP_ID, webhook_secret=secret
        )

    def client(self, *, secret: str | None = WEBHOOK_SECRET) -> AscClient:
        transport = httpx.MockTransport(self.handle)
        return AscClient(self.config(secret=secret), transport=transport, cdn_transport=transport)

    # --- setup helpers ---

    def add(self, doc: dict[str, Any], *, image: bytes | None = None) -> str:
        """Serve ``doc`` by id, and its screenshots (``image``, default a PNG)."""
        asc_id: str = doc["data"]["id"]
        self.submissions[asc_id] = doc
        for shot in doc["data"]["attributes"].get("screenshots") or []:
            self.images.setdefault(shot["url"].split("?")[0], png_bytes() if image is None else image)
        return asc_id

    def list_of(self, resource_type: str, docs: list[dict[str, Any]], page_size: int = 50) -> None:
        """Serve ``docs`` (GET-by-id documents, newest first) as list pages of ``page_size``."""
        pages = []
        for start in range(0, max(len(docs), 1), page_size):
            chunk = docs[start : start + page_size]
            included: list[dict[str, Any]] = []
            for d in chunk:
                for inc in d.get("included", []):
                    if inc not in included:
                        included.append(inc)
            pages.append({"data": [d["data"] for d in chunk], "included": included, "links": {}})
        self.lists[resource_type] = pages
        for doc in docs:
            self.add(copy.deepcopy(doc))

    def fail(
        self,
        match: str | Callable[[httpx.Request], bool],
        status: int,
        body: Any = None,
        times: int | None = 1,
    ) -> None:
        test = (lambda r: match in str(r.url)) if isinstance(match, str) else match
        self.rules.append(Rule(test, status, body, times=times))

    def api_requests(self, path_part: str = "") -> list[httpx.Request]:
        return [r for r in self.requests if r.url.host == API_HOST and path_part in r.url.path]

    def cdn_requests(self) -> list[httpx.Request]:
        return [r for r in self.requests if r.url.host != API_HOST]

    # --- the transport ---

    def handle(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        for rule in self.rules:
            if rule.times != 0 and rule.match(request):
                if rule.times is not None:
                    rule.times -= 1
                return httpx.Response(rule.status, json=rule.body, headers=rule.headers)
        if request.url.host == API_HOST:
            self._check_jwt(request)
            return self._api(request)
        if "authorization" in request.headers:
            self.violations.append(f"Authorization sent to {request.url.host}")
        url = str(request.url.copy_with(query=None))
        if url in self.redirects:
            return httpx.Response(302, headers={"location": self.redirects[url]})
        if url in self.images:
            return httpx.Response(200, content=self.images[url], headers={"content-type": "image/jpeg"})
        return httpx.Response(404)

    def _check_jwt(self, request: httpx.Request) -> None:
        auth = request.headers.get("authorization", "")
        if not auth.startswith("Bearer "):
            self.violations.append(f"no bearer token on {request.url.path}")
            return
        token = auth.removeprefix("Bearer ")
        try:
            header = jwt.get_unverified_header(token)
            claims = jwt.decode(
                token,
                self.key.public_key(),
                algorithms=["ES256"],
                audience="appstoreconnect-v1",
                options={"verify_exp": self.now is None, "verify_iat": False},
            )
        except jwt.PyJWTError as exc:
            self.violations.append(f"bad JWT: {exc}")
            return
        if header.get("alg") != "ES256" or header.get("kid") != KEY_ID or header.get("typ") != "JWT":
            self.violations.append(f"bad JWT header {header}")
        if claims.get("iss") != ISSUER_ID or claims["exp"] - claims["iat"] > 1200:
            self.violations.append(f"bad JWT claims {claims}")

    def _api(self, request: httpx.Request) -> httpx.Response:
        parts = request.url.path.strip("/").split("/")
        if request.method != "GET" or "webhook" in request.url.path:
            return self._webhooks(request, parts)
        # /v1/apps/{app}/{type}
        if len(parts) == 4 and parts[1] == "apps":
            pages = self.lists.get(parts[3], [{"data": [], "included": [], "links": {}}])
            index = int(request.url.params.get("cursor", "0"))
            page = copy.deepcopy(pages[index])
            if index + 1 < len(pages):
                page["links"] = {"next": f"{API}/v1/apps/{parts[2]}/{parts[3]}?cursor={index + 1}&limit=50"}
            return httpx.Response(200, json=page)
        # /v1/{type}/{id}
        if len(parts) == 3 and parts[1].startswith("betaFeedback"):
            if self.reject_include_by_id and "include" in request.url.params:
                body = {"errors": [{"status": "400", "code": "PARAMETER_ERROR.INVALID", "title": "bad"}]}
                return httpx.Response(400, json=body)
            doc = self.submissions.get(parts[2])
            if doc is None:
                return httpx.Response(404, json={"errors": [{"status": "404", "code": "NOT_FOUND"}]})
            doc = copy.deepcopy(doc)
            if "include" not in request.url.params:
                doc.pop("included", None)
            return httpx.Response(200, json=doc)
        # /v1/betaFeedbackCrashSubmissions/{id}/crashLog
        if len(parts) == 4 and parts[3] == "crashLog":
            if parts[2] not in self.crash_logs:
                return httpx.Response(404, json={"errors": [{"status": "404", "code": "NOT_FOUND"}]})
            doc = fixture("crash_log.json")
            doc["data"]["attributes"]["logText"] = self.crash_logs[parts[2]]
            return httpx.Response(200, json=doc)
        # /v1/builds/{id}/preReleaseVersion
        if len(parts) == 4 and parts[1] == "builds" and parts[3] == "preReleaseVersion":
            if parts[2] not in self.versions:
                return httpx.Response(404, json={"errors": [{"status": "404", "code": "NOT_FOUND"}]})
            doc = fixture("pre_release_version.json")
            doc["data"]["attributes"]["version"] = self.versions[parts[2]]
            return httpx.Response(200, json=doc)
        return httpx.Response(404)

    def _webhooks(self, request: httpx.Request, parts: list[str]) -> httpx.Response:
        """The webhook endpoints ``scripts/asc_webhook.py`` uses."""
        body = json.loads(request.content) if request.content else {}
        path = "/".join(parts[1:])
        if request.method == "GET" and path == f"apps/{APP_ID}/webhooks":
            return httpx.Response(200, json={"data": self.webhooks})
        if request.method == "POST" and path == "webhooks":
            attrs = {k: v for k, v in body["data"]["attributes"].items() if k != "secret"}
            hook: dict[str, Any] = {
                "type": "webhooks",
                "id": f"wh{len(self.webhooks) + 1}",
                "attributes": attrs,
            }
            self.webhooks.append(hook)
            return httpx.Response(201, json={"data": hook})
        if request.method == "PATCH" and len(parts) == 3 and parts[1] == "webhooks":
            for hook in self.webhooks:
                if hook["id"] == parts[2]:
                    changes = {k: v for k, v in body["data"]["attributes"].items() if k != "secret"}
                    stored: dict[str, Any] = hook["attributes"]
                    stored.update(changes)
                    return httpx.Response(200, json={"data": hook})
            return httpx.Response(404)
        if request.method == "POST" and path == "webhookPings":
            return httpx.Response(201, json={"data": {"type": "webhookPings", "id": "ping1"}})
        if request.method == "GET" and len(parts) == 4 and parts[3] == "deliveries":
            return httpx.Response(200, json=self.deliveries or {"data": []})
        return httpx.Response(405)
