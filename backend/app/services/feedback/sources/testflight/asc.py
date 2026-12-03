"""The App Store Connect client (docs/specs/feedback.md §3) and its configuration (§7).

One process-wide :class:`AscClient` (:func:`get_client`) talks to
``https://api.appstoreconnect.apple.com`` with an ES256 JWT (:class:`AscToken`), cached and
re-signed after 15 minutes; a 401 re-signs it and retries once. Screenshots come from signed
CDN URLs through a second client that never sends the JWT, only to ``apple.com`` hosts over
https on port 443, with redirects followed by hand and each hop checked (§3.3).

Nothing here logs the JWT, the key or a signed image URL (only its host).
"""

from __future__ import annotations

import logging
import re
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Literal

import httpx
import jwt
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import load_pem_private_key

from app.config import Settings, get_settings
from app.services.feedback.sources.testflight.monitoring import emit

log = logging.getLogger(__name__)

API_HOST = "api.appstoreconnect.apple.com"
API_BASE = f"https://{API_HOST}"
TIMEOUT = httpx.Timeout(20, connect=5)
TOKEN_LIFETIME_SECONDS = 1140  # 19 minutes: inside Apple's 20, with a minute for clock skew
TOKEN_MAX_AGE_SECONDS = 15 * 60  # re-signed once this old
AUDIENCE = "appstoreconnect-v1"
MAX_SCREENSHOT_BYTES = 10 * 1024 * 1024
MAX_REDIRECTS = 3
LIST_LIMIT = 50
# A screenshot download that answers one of these gets fresh URLs and one more try (§3.3).
EXPIRED_STATUSES = frozenset({401, 403, 404, 410})

type Kind = Literal["screenshot", "crash"]
type Clock = Callable[[], float]

RESOURCE_TYPES: dict[Kind, str] = {
    "screenshot": "betaFeedbackScreenshotSubmissions",
    "crash": "betaFeedbackCrashSubmissions",
}
KINDS_BY_TYPE: dict[str, Kind] = {v: k for k, v in RESOURCE_TYPES.items()}
# {B} of §3.2: the build's number and the tester's name and email, included.
INCLUDE_PARAMS = {
    "fields[builds]": "version",
    "fields[betaTesters]": "firstName,lastName,email",
    "include": "build,tester",
}


_URL_QUERY = re.compile(r"(https?://[^\s?#\"']+)\?[^\s\"']*")


def redact_queries(text: str) -> str:
    """``text`` with every URL's query string removed (a CDN URL's query is its signature)."""
    return _URL_QUERY.sub(r"\1?<redacted>", text)


class RedactSignedUrls(logging.Filter):
    """Redacts query strings from httpx's ``HTTP Request: GET <url> ...`` lines, so a signed
    screenshot URL never reaches the logs."""

    def filter(self, record: logging.LogRecord) -> bool:
        message = record.getMessage()
        if "?" in message and "apple.com" in message:
            record.msg, record.args = redact_queries(message), None
        return True


logging.getLogger("httpx").addFilter(RedactSignedUrls())


# --- errors (§3.4) ------------------------------------------------------------------------


class AscError(Exception):
    """A failed App Store Connect request. ``status`` is Apple's HTTP status (None: no answer)."""

    def __init__(self, message: str, status: int | None = None) -> None:
        super().__init__(message)
        self.status = status


class AscAuthError(AscError):
    """401 twice (or 403, :class:`AscForbidden`): the key or its role is wrong. Stops a run."""


class AscForbidden(AscAuthError):
    """403: the key's role is too low."""


class AscGone(AscError):
    """404: the submission (or its tester) was deleted."""


class AscRateLimited(AscError):
    """429: stops a reconcile run at once."""

    def __init__(self, message: str, remaining: int | None) -> None:
        super().__init__(message, 429)
        self.remaining = remaining


class AscUnavailable(AscError):
    """5xx, a timeout or a transport error: retried by the next reconcile run."""


class AscBadRequest(AscError):
    """400. ``codes`` are Apple's error codes (``PARAMETER_ERROR.INVALID`` and the like)."""

    def __init__(self, message: str, codes: list[str]) -> None:
        super().__init__(message, 400)
        self.codes = codes


class AscIncludeRejected(AscBadRequest):
    """Apple refused ``include``/``fields`` on a submission GET by id (§3.2)."""


# Errors that end the ingest or reconcile run they happen in.
STOP_ERRORS: tuple[type[AscError], ...] = (AscAuthError, AscRateLimited)


def parse_remaining(header: str | None) -> int | None:
    """``user-hour-rem`` from ``x-rate-limit: user-hour-lim:3600;user-hour-rem:<n>``, leniently:
    absent or malformed is None, never an error."""
    for part in (header or "").split(";"):
        name, _, value = part.strip().partition(":")
        if name.strip() == "user-hour-rem" and value.strip().isdigit():
            return int(value.strip())
    return None


def _error_codes(response: httpx.Response) -> list[str]:
    try:
        errors = response.json().get("errors")
    except ValueError, AttributeError:
        return []
    if not isinstance(errors, list):
        return []
    return [e["code"] for e in errors if isinstance(e, dict) and isinstance(e.get("code"), str)]


def _failure(response: httpx.Response, what: str) -> AscError:
    status = response.status_code
    message = f"App Store Connect {status} on {what}"
    if status == 401:
        return AscAuthError(message, status)
    if status == 403:
        return AscForbidden(message, status)
    if status == 404:
        return AscGone(message, status)
    if status == 429:
        return AscRateLimited(message, parse_remaining(response.headers.get("x-rate-limit")))
    if status == 400:
        codes = _error_codes(response)
        return AscBadRequest(f"{message} ({', '.join(codes) or 'no code'})", codes)
    if status >= 500:
        return AscUnavailable(message, status)
    return AscError(message, status)


# --- configuration (§7) ---------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class AscConfig:
    key_id: str
    issuer_id: str
    pem: str
    app_id: str
    webhook_secret: str | None

    @property
    def webhook_enabled(self) -> bool:
        return bool(self.webhook_secret)


_INGEST_NAMES = ("QUICKR_ASC_KEY_ID", "QUICKR_ASC_ISSUER_ID", "QUICKR_ASC_KEY_P8", "QUICKR_ASC_APP_ID")


def load_config(settings: Settings) -> AscConfig | None:
    """The configuration, or None when ingest is off.

    Nothing set: None, silently. Partly set (some of the ingest four, or a secret without
    them): ``feedback.config_incomplete`` naming what's missing, and None. A key that can't be
    read or isn't a P-256 PKCS#8 PEM: ``feedback.config_invalid``, and None.
    """
    pem_set = bool(settings.asc_key_p8 or settings.asc_key_p8_file)
    present = {
        "QUICKR_ASC_KEY_ID": bool(settings.asc_key_id),
        "QUICKR_ASC_ISSUER_ID": bool(settings.asc_issuer_id),
        "QUICKR_ASC_KEY_P8": pem_set,
        "QUICKR_ASC_APP_ID": bool(settings.asc_app_id),
    }
    if not all(present.values()):
        if any(present.values()) or settings.asc_webhook_secret:
            missing = [name for name in _INGEST_NAMES if not present[name]]
            emit(logging.WARNING, "feedback.config_incomplete", missing=",".join(missing))
        return None
    try:
        pem = settings.asc_key_p8
        if not pem:
            pem = Path(str(settings.asc_key_p8_file)).read_text()
        pem = pem.replace("\\n", "\n")
        load_private_key(pem)
    except (OSError, ValueError, TypeError) as exc:
        emit(logging.ERROR, "feedback.config_invalid", error=_key_error(exc))
        return None
    return AscConfig(
        key_id=str(settings.asc_key_id),
        issuer_id=str(settings.asc_issuer_id),
        pem=pem,
        app_id=str(settings.asc_app_id),
        webhook_secret=settings.asc_webhook_secret or None,
    )


def _key_error(exc: Exception) -> str:
    # The type and errno only: a key parser's message could quote key material.
    if isinstance(exc, OSError):
        return f"{type(exc).__name__} errno={exc.errno} reading QUICKR_ASC_KEY_P8_FILE"
    return f"{type(exc).__name__}: not a P-256 PKCS#8 PEM"


def load_private_key(pem: str) -> ec.EllipticCurvePrivateKey:
    private = load_pem_private_key(pem.encode(), password=None)
    if not (isinstance(private, ec.EllipticCurvePrivateKey) and isinstance(private.curve, ec.SECP256R1)):
        raise ValueError("not a P-256 key")
    return private


# --- the JWT (§3.1) -------------------------------------------------------------------------


class AscToken:
    """The ES256 JWT for the API key, re-signed once ``TOKEN_MAX_AGE_SECONDS`` old."""

    def __init__(self, config: AscConfig, clock: Clock = time.time) -> None:
        self._private = load_private_key(config.pem)
        self._key_id = config.key_id
        self._issuer_id = config.issuer_id
        self._clock = clock
        self._token = ""
        self._issued_at = 0

    def get(self) -> str:
        if not self._token or self._clock() - self._issued_at >= TOKEN_MAX_AGE_SECONDS:
            self._sign()
        return self._token

    def renew(self, rejected: str) -> None:
        """After Apple refused ``rejected`` with 401: re-sign, unless another request already did."""
        if rejected == self._token:
            self._sign()

    def _sign(self) -> None:
        self._issued_at = int(self._clock())
        self._token = jwt.encode(
            {
                "iss": self._issuer_id,
                "iat": self._issued_at,
                "exp": self._issued_at + TOKEN_LIFETIME_SECONDS,
                "aud": AUDIENCE,
            },
            self._private,
            algorithm="ES256",
            headers={"kid": self._key_id, "typ": "JWT"},
        )


# --- URL checks -------------------------------------------------------------------------------


def _host(url: httpx.URL) -> str:
    try:
        return url.raw_host.decode("ascii").lower()
    except UnicodeDecodeError:
        return ""


def url_host(url: str) -> str:
    """The URL's host, for logs ("-" when it doesn't parse)."""
    try:
        return _host(httpx.URL(url)) or "-"
    except httpx.InvalidURL:
        return "-"


def allowed_image_url(url: str) -> bool:
    """§3.3: https, port 443 (explicit or default), no userinfo, and a host that is ``apple.com``
    or ends in ``.apple.com`` (IDNA-normalised, case-insensitive)."""
    try:
        parsed = httpx.URL(url)
    except httpx.InvalidURL:
        return False
    host = _host(parsed)
    return (
        parsed.scheme == "https"
        and parsed.port in (None, 443)
        and not parsed.userinfo
        and (host == "apple.com" or host.endswith(".apple.com"))
    )


def allowed_next_link(url: str) -> bool:
    """§3.2: ``links.next`` is followed only on Apple's API host, over https, port 443, no userinfo."""
    try:
        parsed = httpx.URL(url)
    except httpx.InvalidURL:
        return False
    return (
        parsed.scheme == "https"
        and parsed.port in (None, 443)
        and not parsed.userinfo
        and _host(parsed) == API_HOST
    )


# --- the client -------------------------------------------------------------------------------


@dataclass(slots=True)
class Download:
    """A screenshot download: the bytes, or why not.

    ``error`` is ``too_large`` (final) or ``download_failed`` (retryable); ``reason`` says why it
    failed (``blocked_destination``, ``http_<status>``, ``too_many_redirects``, a transport
    error's type); ``expired`` is a status that calls for fresh URLs (§3.3).
    """

    data: bytes | None = None
    error: str | None = None
    reason: str | None = None
    status: int | None = None
    hosts: list[str] = field(default_factory=list)

    @property
    def expired(self) -> bool:
        return self.status in EXPIRED_STATUSES


class AscClient:
    """App Store Connect for one key and app. Construct it over an ``httpx.MockTransport`` in tests."""

    def __init__(
        self,
        config: AscConfig,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
        cdn_transport: httpx.AsyncBaseTransport | None = None,
        clock: Clock = time.time,
    ) -> None:
        self.config = config
        self._token = AscToken(config, clock)
        self._api = httpx.AsyncClient(
            base_url=API_BASE, timeout=TIMEOUT, follow_redirects=False, transport=transport
        )
        # Never the JWT here: the CDN gets plain GETs.
        self._cdn = httpx.AsyncClient(timeout=TIMEOUT, follow_redirects=False, transport=cdn_transport)
        # False once Apple refused include/fields on a GET by id (§3.2): process-wide.
        self.by_id_include_supported = True
        self._versions: dict[str, str] = {}  # build id -> marketing version (never changes)

    async def aclose(self) -> None:
        await self._api.aclose()
        await self._cdn.aclose()

    # --- API requests ---

    async def request(
        self,
        method: str,
        url: str,
        *,
        params: dict[str, Any] | None = None,
        json: Any = None,
        what: str | None = None,
    ) -> Any:
        """One API call; the JSON answer (None when empty). Raises :class:`AscError`."""
        what = what or url.split("?", 1)[0]
        for attempt in (1, 2):
            token = self._token.get()
            try:
                response = await self._api.request(
                    method, url, params=params, json=json, headers={"Authorization": f"Bearer {token}"}
                )
            except httpx.HTTPError as exc:
                raise AscUnavailable(f"App Store Connect {type(exc).__name__} on {what}") from None
            remaining = parse_remaining(response.headers.get("x-rate-limit"))
            log.debug(
                "App Store Connect %s %s: %d, rate limit remaining %s",
                method,
                what,
                response.status_code,
                remaining,
            )
            if response.status_code == 401 and attempt == 1:
                self._token.renew(token)
                continue
            if response.is_success:
                try:
                    return response.json() if response.content else None
                except ValueError:
                    raise AscUnavailable(f"App Store Connect sent invalid JSON on {what}") from None
            raise _failure(response, what)
        raise AssertionError("unreachable")

    async def submission(self, kind: Kind, asc_id: str, *, include: bool = True) -> dict[str, Any]:
        """One submission, with its build and tester when ``include`` (and Apple accepts it)."""
        path = f"/v1/{RESOURCE_TYPES[kind]}/{asc_id}"
        if not (include and self.by_id_include_supported):
            return dict(await self.request("GET", path, what=f"{RESOURCE_TYPES[kind]}/{{id}}"))
        try:
            return dict(
                await self.request("GET", path, params=INCLUDE_PARAMS, what=f"{RESOURCE_TYPES[kind]}/{{id}}")
            )
        except AscBadRequest as exc:
            if not any(code.startswith("PARAMETER_ERROR") for code in exc.codes):
                raise
            if self.by_id_include_supported:
                self.by_id_include_supported = False
                emit(
                    logging.WARNING,
                    "feedback.fetch_failed",
                    asc_id=asc_id,
                    kind=kind,
                    stage="submission",
                    http_status=400,
                    error="include_rejected",
                )
            raise AscIncludeRejected(str(exc), exc.codes) from None

    async def crash_log(self, asc_id: str) -> str | None:
        """The crash log's text; None when Apple no longer has it (404: past 120 days)."""
        try:
            doc = await self.request(
                "GET",
                f"/v1/betaFeedbackCrashSubmissions/{asc_id}/crashLog",
                params={"fields[betaCrashLogs]": "logText"},
                what="betaFeedbackCrashSubmissions/{id}/crashLog",
            )
        except AscGone:
            return None
        text = ((doc or {}).get("data") or {}).get("attributes", {}).get("logText")
        if not isinstance(text, str):
            raise AscError("the crash log has no logText")
        return text

    async def app_version(self, build_id: str) -> str:
        """The build's marketing version (its pre-release version), cached per build."""
        if build_id in self._versions:
            return self._versions[build_id]
        doc = await self.request(
            "GET",
            f"/v1/builds/{build_id}/preReleaseVersion",
            params={"fields[preReleaseVersions]": "version"},
            what="builds/{id}/preReleaseVersion",
        )
        version = ((doc or {}).get("data") or {}).get("attributes", {}).get("version")
        if not isinstance(version, str):
            raise AscError("the pre-release version has no version")
        self._versions[build_id] = version
        return version

    async def list_page(self, kind: Kind, next_url: str | None = None) -> dict[str, Any]:
        """One page of the app's submissions, newest first. ``next_url`` must have passed
        :func:`allowed_next_link`."""
        what = f"apps/{{id}}/{RESOURCE_TYPES[kind]}"
        if next_url is not None:
            return dict(await self.request("GET", next_url, what=what))
        params = {"sort": "-createdDate", "limit": str(LIST_LIMIT), **INCLUDE_PARAMS}
        path = f"/v1/apps/{self.config.app_id}/{RESOURCE_TYPES[kind]}"
        return dict(await self.request("GET", path, params=params, what=what))

    # --- screenshots ---

    async def download(self, url: str) -> Download:
        """Fetch one screenshot, at most ``MAX_SCREENSHOT_BYTES``, following up to
        ``MAX_REDIRECTS`` redirects by hand. Every URL is checked before it is requested."""
        result = Download()
        current = url
        for _hop in range(MAX_REDIRECTS + 1):
            result.hosts.append(url_host(current))
            if not allowed_image_url(current):
                result.error, result.reason = "download_failed", "blocked_destination"
                return result
            try:
                async with self._cdn.stream("GET", current) as response:
                    if response.is_redirect:
                        location = response.headers.get("location")
                        if not location:
                            result.error, result.reason = "download_failed", "redirect_without_location"
                            return result
                        current = str(httpx.URL(current).join(location))
                        continue
                    if response.status_code != 200:
                        result.error, result.status = "download_failed", response.status_code
                        result.reason = f"http_{response.status_code}"
                        return result
                    data = bytearray()
                    async for chunk in response.aiter_bytes():
                        data += chunk
                        if len(data) > MAX_SCREENSHOT_BYTES:
                            result.error, result.reason = "too_large", "too_large"
                            return result
                    result.data = bytes(data)
                    return result
            except httpx.HTTPError as exc:
                result.error, result.reason = "download_failed", type(exc).__name__
                return result
        result.error, result.reason = "download_failed", "too_many_redirects"
        return result


class _Holder:
    """The process-wide configuration and client (read once; :func:`reset` for tests)."""

    loaded = False
    config: AscConfig | None = None
    client: AscClient | None = None


def get_config() -> AscConfig | None:
    """The configuration, or None when ingest is off (read once per process)."""
    if not _Holder.loaded:
        _Holder.loaded = True
        _Holder.config = load_config(get_settings())
    return _Holder.config


def get_client() -> AscClient | None:
    """The process-wide client, or None when ingest is off."""
    config = get_config()
    if config is None:
        return None
    if _Holder.client is None:
        _Holder.client = AscClient(config)
    return _Holder.client


async def reset() -> None:
    """Forget the configuration and close the client (app shutdown; tests)."""
    client, _Holder.client = _Holder.client, None
    _Holder.loaded, _Holder.config = False, None
    if client is not None:
        await client.aclose()
