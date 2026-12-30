# Spec: TestFlight feedback in trackR (#377)

**Status:** accepted for implementation (revision 2, 2026-12-03: multi-source names, §2.5, §18). **Issue:** #377 (design, research answers and the owner's decisions). **Applies to:** the backend (tables, App Store Connect client, webhook, reconcile job, REST, MCP), the PWA, the iOS app, and IaaC (Cloudflare Access, secrets, webhook registration, alerts). **API:** additive, **no `api_level` bump** ([client-versions.md](client-versions.md) §2). **Branch:** `feat/feedback`; one WP branch `feedback/<wp>` each (§15).

**App Store Connect access:** the existing Team key and app are documented in the `app-store-connect` skill (`.claude/skills/app-store-connect/SKILL.md`, branch `chore/asc-key-skill`): key `269M6QBDLK` (role **Admin**), issuer `d667922c-512c-42aa-92ff-ea48737b9153`, app id `6825448752` ("trackR App", bundle `com.bahumia.quickr`), 1Password item `service/quickr/asc-api-key` in `Ansible-Homelab-Secrets`. Ad-hoc scripts against it MUST use `uv run --no-project --with …`: `uv run --with …` inside `backend/` re-syncs and strips `backend/.venv`.

**Normative language.** **MUST**, **MUST NOT**, **SHOULD** and **MAY** follow RFC 2119. **[be]**, **[pwa]**, **[ios]** and **[iaac]** mark who implements a rule.

## Purpose

TestFlight feedback (screenshots with a comment, and crash reports) lands in trackR's own Postgres automatically and is readable, with its screenshots, through REST, MCP, the PWA and the iOS app. An agent can then say "show me the latest feedback", see the screenshots and act on them.

The owner's decisions (2026-12-03), which this spec MUST NOT weaken:

1. Feedback is **just another part of the app**: the same auth as everything else (the Access service token, PWA SSO, MCP's token), no admin role, no extra gate, no separate API.
2. `issue_url` is optional and **never set automatically**. Only a person (or an agent the person asked, interactively) sets it.
3. Screenshots are stored **in Postgres**, in their own table, never loaded by list queries, with a per-image size cap.
4. Field selection is **opt-in**: an `include` parameter on list and get, identical on REST and MCP. By default only the basics come back.
5. The webhook path gets its own Cloudflare Access app whose Bypass includes **only `17.0.0.0/8`** (not Everyone), the backend verifies the HMAC, and a reconcile poll is the safety net.
6. Additive API: no `api_level` bump.

## 1. Overview

```
TestFlight tester ──> App Store Connect ──POST (HMAC-signed pointer)──> Cloudflare (Access path app, bypass 17/8)
                                                                        └─> nginx ─> POST /api/v1/webhooks/app-store-connect
                                                                                       │ verify HMAC, 200 at once
                                                                                       └─ background: ingest(asc_id)
reconcile job (every 10 min) ── list newest first ──> ingest(asc_id) for anything missing or partial
ingest(asc_id): GET submission (+build, +tester) → GET crash log (crashes) → GET build's app version
                → download screenshots (signed, expiring URLs) → one transaction: feedback + screenshots + crash log
REST /api/v1/feedback… · MCP list_feedback / get_feedback / update_feedback · PWA Settings ▸ Feedback · iOS Settings ▸ Feedback
```

The webhook only says "submission X was created"; the backend always fetches the record itself. Webhook and reconcile share one ingest pipeline (§4), so both paths produce identical rows.

## 2. Data model [be]

One Alembic migration, `backend/alembic/versions/20261203_a8b5c1d6e437_feedback.py`, `revision = "a8b5c1d6e437"`, `down_revision = "f7a4b0c5d326"` (topic appearance, the current head). It creates four tables (§2.1–§2.4) and three native enums, and its downgrade drops them. ORM models go in `backend/app/models.py`; `test_migrations` (models match migrations) MUST pass.

### 2.1 `feedback`: one row per Apple submission

| column | type | notes |
| --- | --- | --- |
| `id` | `uuid` PK | server-generated `uuid4` |
| `source` | `text NOT NULL` | where it came from: a `FeedbackSourceName` value (§2.5; today only `testflight`). Text, not a PG enum, so a new source needs no enum migration; the app validates it |
| `source_id` | `text NOT NULL` | the source's own id for the item (TestFlight: Apple's submission id). `UNIQUE (source, source_id)` (`uq_feedback_source_id`): the ingest dedupe key |
| `kind` | enum `feedback_kind` (`screenshot`, `crash`) | what it is. Extensible per source: TestFlight has these two (from the resource type); a future source may add values such as `text` or `review` (an enum migration) |
| `status` | enum `feedback_status` (`new`, `triaged`, `done`, `wontfix`) | `NOT NULL`, server default `new` |
| `comment` | `text NULL` | `comment` |
| `reporter_email`, `reporter_first_name`, `reporter_last_name` | `text NULL` | who sent it (TestFlight: the `email` attribute; `firstName`/`lastName` from the included `betaTesters`) |
| `app_version`, `build_number`, `build_bundle_id` | `text NULL` | §4.2 |
| `device_model`, `device_family`, `device_platform`, `app_platform`, `os_version`, `architecture`, `locale`, `time_zone`, `connection_type`, `paired_apple_watch` | `text NULL` | the attribute verbatim (Apple's enum strings such as `WIFI`, `IPHONE`, `IOS` are kept as given) |
| `battery_percent`, `screen_width_pt`, `screen_height_pt` | `integer NULL` |  |
| `app_uptime_ms`, `disk_bytes_available`, `disk_bytes_total` | `bigint NULL` |  |
| `submitted_at` | `timestamptz NOT NULL` | `createdDate` |
| `received_at` | `timestamptz NOT NULL` | server default `now()` |
| `source_data` | `jsonb NOT NULL` | a small document owned by the source definition: what the source keeps beyond the common columns (TestFlight: §4.2). At most `MAX_SOURCE_DATA_BYTES` serialised (§2.5) |
| `missed_delivery` | `boolean NOT NULL` | default false; §6.3: reconcile stored it and the webhook never announced it |
| `missed_counted_at` | `timestamptz NULL` | §6.3: when a completed run counted that miss; null until then |
| `webhook_event_id` | `text NULL` | the Apple event id of the delivery that first announced it; null when reconcile found it first |
| `ingest_state` | enum `feedback_ingest_state` (`complete`, `partial`, `failed`) | `NOT NULL`, default `complete`; §4.4 |
| `ingest_attempts` | `integer NOT NULL` | default 1 |
| `ingest_error` | `text NULL` | the last error, short (≤ 500 chars), for `partial`/`failed` |
| `note` | `text NULL` | triage note, ≤ 4000 chars |
| `issue_url` | `text NULL` | triage link, ≤ 2048 chars; `CHECK (issue_url ~ '^https?://')` (`ck_feedback_issue_url`) |
| `updated_at` | `timestamptz NOT NULL` | default `now()`, `onupdate=now()` |

Indexes: `ix_feedback_submitted` on `(submitted_at, id)` (the list order, scanned backwards) and `ix_feedback_status_submitted` on `(status, submitted_at, id)`. No other index: the table stays small (a few hundred rows a year).

### 2.2 `feedback_screenshots`

| column | type | notes |
| --- | --- | --- |
| `feedback_id` | `uuid NOT NULL` FK `feedback.id ON DELETE CASCADE` | PK part 1 |
| `position` | `integer NOT NULL` | PK part 2: the index in Apple's `screenshots` array, from 0. The API calls it `index` |
| `width`, `height` | `integer NULL` | Apple's `width`/`height` |
| `content_type` | `text NULL` | sniffed from the bytes (§4.3), never taken from Apple's header alone |
| `byte_size` | `integer NULL` | size of the downloaded bytes |
| `sha256` | `text NULL` | lowercase hex of the bytes; the image ETag |
| `data` | `bytea NULL` | the image. Null when unavailable (`error` says why) |
| `error` | `text NULL` | `too_large`, `unsupported_type` or `download_failed`; null when `data` is set |

`MAX_SCREENSHOT_BYTES = 10 * 1024 * 1024` (10 MiB) per image. The ORM maps `data` with `deferred()`, and no list query selects it or joins this table except for the explicit metadata columns (§9.3). `CHECK ((data IS NULL) <> (error IS NULL))` (`ck_feedback_screenshot_data_or_error`).

### 2.3 `feedback_crash_logs`

| column | type | notes |
| --- | --- | --- |
| `feedback_id` | `uuid` PK, FK `feedback.id ON DELETE CASCADE` |  |
| `log_text` | `text NOT NULL` | `logText`, cut to `MAX_CRASH_LOG_CHARS = 2_000_000` code points |
| `truncated` | `boolean NOT NULL` | true when cut |
| `fetched_at` | `timestamptz NOT NULL` | default `now()` |

Only `kind = crash` rows have one. Apple keeps crash logs for **120 days**, so they MUST be fetched at ingest (§4.1).

### 2.4 `feedback_webhook_events`: what the webhook announced

| column | type | notes |
| --- | --- | --- |
| `event_id` | `text` PK | Apple's event id (`data.id`); a redelivery repeats it |
| `source` | `text NOT NULL` | the source whose webhook received it (`testflight`) |
| `source_id` | `text NOT NULL` | the announced item (TestFlight: the submission id) |
| `event_type` | `text NOT NULL` | `data.type` |
| `received_at` | `timestamptz NOT NULL` | default `now()` |

Index `ix_feedback_webhook_events_source_id` on `(source, source_id)`. One row per signed submission event (pings and ignored types are not stored), inserted `ON CONFLICT (event_id) DO NOTHING` by the webhook before it answers (§5.1 step 6). It is the record of which submissions the webhook delivered, whatever then happened to their ingest, and it is how reconcile tells a **missed delivery** from a failed fetch (§6.3).

### 2.5 Sources

`FeedbackSourceName` (a `StrEnum` in `app/models.py`, and `Literal` in the schemas) lists the sources; today only `testflight`. Shared code (the tables, `services/feedback/queries.py`, `services/feedback/common.py`, REST and MCP) is source-agnostic; each source lives under `backend/app/services/feedback/sources/<name>/` (TestFlight: `asc.py`, `ingest.py`, `webhook.py`, `reconcile.py`, `monitoring.py`). How to add one: §18.

**`source_data` size cap:** `MAX_SOURCE_DATA_BYTES = 64 * 1024`, measured as compact UTF-8 JSON. Each source names its **bulky keys** (its verbatim payloads). When a document is over the cap, the shared `cap_source_data` adds `"truncated": true` and sets the bulky keys to `null`, in the source's order, until it fits; scalar keys are kept, unless they alone are over the cap, when the document becomes just `{"truncated": true}`. It logs `feedback.source_data_truncated` (warning: `source`, `source_id`, `bytes`). Nothing is lost that a column holds (the comment, device and build stay in their columns, uncapped).

**Retention:** unlimited. trackR never deletes anything at Apple (Apple itself drops crash logs after 120 days and drops a tester's feedback when the tester is deleted; our copy stays). Feedback is not part of the change feed (`change_log`) and is never synced into the iOS store.

## 3. App Store Connect client [be]

`backend/app/services/feedback/sources/testflight/asc.py`: `AscConfig` (from settings), `AscToken` (the JWT cache) and `AscClient` (one `httpx.AsyncClient`, HTTP/1.1, `timeout=httpx.Timeout(20, connect=5)`, base `https://api.appstoreconnect.apple.com`). Tests construct `AscClient` over an `httpx.MockTransport` (§14.1).

### 3.1 JWT

ES256, signed with PyJWT and the `.p8` key (the same loading and P-256 check as `ProviderToken` in `services/push/apns.py`):

- header: `{"alg": "ES256", "kid": <QUICKR_ASC_KEY_ID>, "typ": "JWT"}`;
- payload: `{"iss": <QUICKR_ASC_ISSUER_ID>, "iat": now, "exp": now + 1140, "aud": "appstoreconnect-v1"}`. 19 minutes, inside Apple's 20-minute maximum with a minute for clock skew.

The token is cached and re-signed once it is 15 minutes old. On a 401 from Apple it is re-signed once and the request retried once; a second 401 is `AscAuthError` (logged `feedback.auth_failed`, §8).

### 3.2 Requests used

Every request sends `Authorization: Bearer <jwt>`. `{B}` below is `fields[builds]=version&fields[betaTesters]=firstName,lastName,email&include=build,tester`.

| purpose | request | used by |
| --- | --- | --- |
| one screenshot submission | `GET /v1/betaFeedbackScreenshotSubmissions/{id}?{B}` | webhook, retries |
| one crash submission | `GET /v1/betaFeedbackCrashSubmissions/{id}?{B}` | webhook, retries |
| a crash log | `GET /v1/betaFeedbackCrashSubmissions/{id}/crashLog?fields[betaCrashLogs]=logText` | ingest |
| list screenshot submissions | `GET /v1/apps/{app_id}/betaFeedbackScreenshotSubmissions?sort=-createdDate&limit=50&{B}`, then `links.next` | reconcile |
| list crash submissions | `GET /v1/apps/{app_id}/betaFeedbackCrashSubmissions?sort=-createdDate&limit=50&{B}`, then `links.next` | reconcile |
| a build's marketing version | `GET /v1/builds/{build_id}/preReleaseVersion?fields[preReleaseVersions]=version` | ingest |
| webhooks (script only, §13.4) | `GET /v1/apps/{app_id}/webhooks`, `POST /v1/webhooks`, `PATCH /v1/webhooks/{id}`, `POST /v1/webhookPings`, `GET /v1/webhooks/{id}/deliveries` | `scripts/asc_webhook.py` |

The submission GET-by-id is documented without its query parameters in the DocC we pulled; the client sends the same `include`/`fields` as the list (Apple's standard pattern). If Apple rejects them (400 with error code `PARAMETER_ERROR.*`), the client sets a process-wide flag `by_id_include_supported = False` and logs `feedback.fetch_failed stage=submission error=include_rejected` once. While the flag is false, a webhook delivery does not fetch by id: it requests an immediate reconcile run (§6.1; the list endpoints document `include`), and partial-row retries (§4.4) fetch by id **without** `{B}`, since they only need fresh screenshot URLs and already have the build and tester.

`links.next` is followed only when it parses as `https://api.appstoreconnect.apple.com/...` exactly: scheme `https`, that host, no userinfo, no port (or 443). Anything else ends the listing with `feedback.fetch_failed stage=list error=bad_next_link`.

Marketing versions are cached in-process by build id (a dict, no expiry: a build's version never changes). A failed lookup makes the row `partial` (`ingest_error = "app_version"`), so a retry fills it (§4.4).

### 3.3 Screenshot downloads

The image `url` is a signed CDN URL. It is fetched with a **separate** client that MUST NOT send the `Authorization` header (the JWT must never reach the CDN) and streams with the size cap: the download stops at `MAX_SCREENSHOT_BYTES + 1` bytes and records `too_large`.

**Destination checks:** the URLs come from Apple's authenticated API, so the check is a host allow-list, not address pinning. The URL and every redirect target MUST be `https`, on port 443 (explicit or default), without userinfo, and its host MUST be `apple.com` or end in `.apple.com` (compared case-insensitively, after IDNA normalisation; the one observed is `tf-feedback.itunes.apple.com`). The client is a plain `httpx.AsyncClient` (no IP pinning) with `follow_redirects=False`; redirects are followed by hand, at most 3, each hop checked before it is requested (an httpx `request` event hook that raises on a disallowed URL is an acceptable equivalent). A failed check records `download_failed` and logs `feedback.fetch_failed stage=screenshot error=blocked_destination host=<host>`; no request is sent to a blocked host. `feedback.ingested` still logs the image hosts seen.

Observed 2026-12-03: one screenshot, `image/jpeg`, 232 KB, 1320×2868, fetched without any auth header; `expirationDate` was `2026-12-09T00:00:00Z`, about 5¼ days after the fetch (it looks rounded to a day). Downloading at ingest stays the rule.

Apple doesn't document the URLs' lifetime, so: when `expirationDate` is in the past, or the download answers 401, 403, 404 or 410, the client fetches the submission again by id (fresh URLs, matched by array index) and retries that image once. Any other failure (timeout, 5xx, a second failure) records `download_failed`.

### 3.4 Errors

| Apple answer | client raises | effect |
| --- | --- | --- |
| 401 twice | `AscAuthError` | the ingest or reconcile run stops; `feedback.auth_failed` |
| 403 (role too low) | `AscForbidden` | as 401: `feedback.auth_failed` with `status=403` |
| 404 on a submission | `AscGone` | the tester or submission was deleted: no row (new) or `failed` (existing) |
| 429 `RATE_LIMIT_EXCEEDED` | `AscRateLimited` | the reconcile run stops at once; webhook ingests are retried by the next reconcile; `feedback.rate_limited` |
| 5xx, timeout, transport error | `AscUnavailable` | the ingest fails (§4.4); retried by reconcile |

The client logs the rate-limit header at debug level. Observed form (2026-12-03): `x-rate-limit: user-hour-lim:3600;user-hour-rem:<n>`; parse `user-hour-rem` leniently (absent or malformed → unknown, never an error). Errors MUST NOT log the JWT, the key or a signed image URL (log the host only).

## 4. Ingest pipeline [be]

`backend/app/services/feedback/sources/testflight/ingest.py`: `async def ingest(db_factory, client, kind, asc_id, *, resource=None, event_id=None) -> IngestOutcome`. `resource` is the list item (with its `included`) when reconcile already has it; otherwise the submission is fetched by id.

### 4.1 Steps

1. **Lock and skip known rows.** Take the per-submission lock (below). Then, if a row with `source = 'testflight'` and this `source_id` (the `asc_id`) is `complete` or `failed`, return `duplicate` (no Apple call). A `partial` row continues as a retry (§4.4).
2. **Fetch** the submission (unless given) with its build and tester (§3.2). `AscGone` → return `gone`. A missing tester (none included) is not an error: those columns stay null.
3. **Crash log** (crashes only): `GET …/crashLog`. A 404 here means Apple no longer has it (past 120 days): the row is still stored, without a crash log, and is `complete`. Any other failure makes the row `partial`.
4. **Marketing version** (§3.2); a failure makes the row `partial`.
5. **Screenshots** (screenshot submissions only), sequentially, in array order (§3.3, §4.3). `too_large` and `unsupported_type` are final; `download_failed` makes the row `partial`.
6. **Store**, in one transaction, after every network call (no transaction is open during a download): an `INSERT` for a new row, with **one `feedback_screenshots` row per Apple screenshot** from the start (bytes, or the `error`) and the crash log if fetched; or, for a `partial` row, an `UPDATE` of its scalar columns, an `UPDATE` of each screenshot row whose `error` is `download_failed` and that now downloaded (`data`, `content_type`, `byte_size`, `sha256`, `width`, `height` set, `error` null, or `error` changed to `too_large`/`unsupported_type`), and an `INSERT` of the crash log if it was missing. `too_large` and `unsupported_type` are final and never retried. A screenshot that already has bytes is **never replaced** (its URL and ETag stay valid for ever, §9.6); a retry only fills screenshots that have none. Screenshots and the crash log are written in the same transaction. Status, note and issue URL are never touched by ingest.
7. **Log** `feedback.ingested` (or `feedback.ingest_partial`) with `asc_id`, `kind`, `screenshots`, `image_hosts` (the CDN host names, comma-separated), `source` (`webhook` or `reconcile`), `state`, `duration_ms`.

**Per-submission lock:** the whole ingest of one `asc_id`, network calls included, holds a session-level advisory lock, `pg_advisory_lock(1902866948, hashtext(asc_id))` (the two-key form; the first key is `0x716B7204`, reserved for feedback ingest), on a dedicated pooled connection that runs no transaction and is unlocked in `finally`. It serialises the webhook and reconcile across tasks and processes; the second ingest then sees the first one's row at step 1. The unique constraint on `asc_id` stays as the final guarantee (a violation is a bug, logged with the traceback).

### 4.2 Field mapping

| Apple (documented name) | column | API group (§9.2) |
| --- | --- | --- |
| (constant) | `source = 'testflight'` | basics |
| resource `id` | `source_id` | `ingest` |
| resource `type` (`betaFeedbackScreenshotSubmissions` / `betaFeedbackCrashSubmissions`) | `kind` (`screenshot` / `crash`) | basics |
| `createdDate` | `submitted_at` | basics |
| `comment` | `comment` | `comment` (and the basics' `summary`) |
| `email` | `reporter_email` | `reporter` |
| included `betaTesters` `firstName`, `lastName` | `reporter_first_name`, `reporter_last_name` | `reporter` |
| included `builds` `version` (the build number, `CFBundleVersion`) | `build_number` | `build` |
| `GET /v1/builds/{id}/preReleaseVersion` → `version` | `app_version` | `build` |
| relationship `build.data.id` | `source_data.asc_build_id` | `source_data` |
| `buildBundleId` | `build_bundle_id` | `build` |
| `deviceModel`, `deviceFamily`, `devicePlatform`, `appPlatform`, `osVersion`, `architecture`, `locale`, `timeZone`, `connectionType`, `pairedAppleWatch` | `device_model`, `device_family`, `device_platform`, `app_platform`, `os_version`, `architecture`, `locale`, `time_zone`, `connection_type`, `paired_apple_watch` | `device` |
| `batteryPercentage`, `appUptimeInMilliseconds`, `diskBytesAvailable`, `diskBytesTotal`, `screenWidthInPoints`, `screenHeightInPoints` | `battery_percent`, `app_uptime_ms`, `disk_bytes_available`, `disk_bytes_total`, `screen_width_pt`, `screen_height_pt` | `device` |
| `screenshots[i].{url, width, height, expirationDate}` | `feedback_screenshots` row `position = i` (`width`, `height`; the URL is not kept) | `screenshots` |
| crash log `logText` | `feedback_crash_logs.log_text` | `crash_log` |
| everything | `source_data.resource` = the resource, `source_data.included` = `[<its build>, <its tester>]` (those present), where each `resource.attributes.screenshots[i].url` is cut to its scheme, host and path (the query string, which holds the signature, and any fragment are removed) | `source_data` |

**TestFlight `source_data`** (`source = 'testflight'`): `{"asc_build_id": str | null, "resource": object | null, "included": list | null}`, plus `"truncated": true` when capped (§2.5). Its bulky keys, in order: `included`, then `resource`. A partial retry fetched by id without `include` (§3.2) keeps the stored `source_data` and the reporter and build columns.

**Observed shapes (real responses, 2026-12-03):** a screenshot submission came back with `relationships.build = {"data": null}` and no `builds` in `included`: a submission may have **no build**. That is not an error and not `partial`: the build columns stay null and no marketing-version lookup happens. `appUptimeInMilliseconds` and `pairedAppleWatch` were `null`. `deviceModel` is Apple's machine id (`iPhone17_2`), not a marketing name. The crash submission's `crashLog` relationship has only `links` (fetch it with §3.2's request). The included build carried `version` (`20261021.194105`) and a `preReleaseVersion` relationship.

Unknown or missing attributes map to null; an attribute of the wrong JSON type is stored as null and logged once (`feedback.unexpected_field`, with the name, never the value). `source_data.resource` keeps it either way. `submitted_at` missing or unparsable is the only fatal mapping error (the row isn't stored; `feedback.fetch_failed stage=map`).

### 4.3 Accepted image types

The stored `content_type` comes from the bytes' signature, not from the CDN header: PNG (`89 50 4E 47 0D 0A 1A 0A`) → `image/png`, JPEG (`FF D8 FF`) → `image/jpeg`, HEIC/HEIF (`ftyp` box with brand `heic`, `heix`, `mif1` or `msf1`) → `image/heic`, WebP (`RIFF….WEBP`) → `image/webp`. Anything else is `unsupported_type`: no bytes are stored, because the image endpoint serves stored bytes from trackR's own origin and MUST NOT serve something a browser could render as a page.

### 4.4 Partial rows and retries

A row is `partial` when its crash log, its marketing version or a screenshot hit a retryable failure. Reconcile (§6.2) retries `partial` rows with `ingest_attempts < 10`, refetching the submission by id; each retry increments `ingest_attempts`, and a row is retried **at most once per run**. A retry that completes sets `complete`; the 10th failed attempt, or `AscGone`, sets `failed` and keeps whatever was stored. `failed` rows are never retried automatically.

A failure **before** a row exists (the submission GET fails) stores nothing; reconcile's overlap window catches it within an interval, and the daily full sweep catches anything older (§6.2).

## 5. Webhook route [be]

`backend/app/services/feedback/sources/testflight/webhook.py`: `webhook_router`, included in `create_app()` with prefix `/api/v1`.

- **Route:** `POST /api/v1/webhooks/app-store-connect`, `include_in_schema=False`. It is not a client API: it is absent from `openapi.json`, so the generated clients, the iOS endpoint table and the request-golden coverage (which all read the schema) never see it.
- **No client headers:** the path is added to `ClientVersionMiddleware.exempt` (it would pass anyway, since Apple sends no `X-QuickR-Client`). It takes no `ExpectIdentity`. The identity middleware still adds its headers; that is harmless.
- **Auth:** none at the app level beyond the HMAC: like every route, it sits behind Cloudflare Access, here the path app with the 17/8 bypass (§13.2).

### 5.1 Handling, in order

| step | condition | answer |
| --- | --- | --- |
| 1 | ingest isn't configured or the webhook secret is unset (§7) | **503** Problem `feedback_disabled` |
| 2 | the raw body is over 64 KiB (read with a cap, not trusting `Content-Length`) | **413** Problem `payload_too_large` |
| 3 | the signature doesn't verify (§5.2) | **401** Problem `invalid_signature`; log `feedback.signature_rejected` with `reason` (`missing`, `malformed`, `mismatch`), `cf_connecting_ip`, `bytes` |
| 4 | the body isn't JSON or has no `data.type` string | **400** Problem `invalid_payload` |
| 5 | `data.type` contains `ping` (case-insensitive; `webhookPingCreated` is the expected value, but Apple doesn't document it) | **200** `{"status": "pong"}`; log `feedback.webhook_ping` with `event_id`, `event_type`, `cf_connecting_ip`, `client_ip` |
| 6 | `data.type` is `betaFeedbackScreenshotSubmissionCreated` or `betaFeedbackCrashSubmissionCreated` with a non-empty `data.relationships.instance.data.id` | **200** `{"status": "accepted"}` (or `{"status": "duplicate"}` when a `complete`/`failed` row has that `asc_id`); insert the `feedback_webhook_events` row (§2.4) first; log `feedback.webhook_received` with `event_id`, `event_type`, `asc_id`, `cf_connecting_ip`; schedule the ingest (§5.3) unless duplicate |
| 7 | one of those two types without a non-empty string `data.id` (the event id) or instance id | **400** Problem `invalid_payload` |
| 8 | any other `data.type` | **200** `{"status": "ignored"}`; log `feedback.webhook_ignored` with `event_id`, `event_type`, `cf_connecting_ip` |

The payload's `data.type` is camelCase (`betaFeedbackScreenshotSubmissionCreated`), while subscriptions use the upper-snake `WebhookEventType` names (`BETA_FEEDBACK_SCREENSHOT_SUBMISSION_CREATED`). The kind comes from `data.type`, not from `relationships.instance.data.type`, but the two MUST agree (`betaFeedbackScreenshotSubmissions` / `betaFeedbackCrashSubmissions`), or it is a 400. `data.id` is the Apple event id (a redelivery repeats it). Success bodies are tiny JSON (`application/json`), which Apple stores in its delivery log. Problems use the usual envelope (`app.schemas.base.Problem`) via new `DomainError` subclasses `FeedbackDisabled` (503), `InvalidSignature` (401), `InvalidPayload` (400) and `PayloadTooLarge` (413) in `app/errors.py`.

`cf_connecting_ip` is the `CF-Connecting-IP` request header verbatim (or `-` when absent); `client_ip` is `request.client.host`. They are **diagnostics**, used once to learn Apple's source range (§13.4); nothing in the app trusts them. The security boundary is: the origin is reachable from the internet only through the Cloudflare tunnel, so on that path the header is set by Cloudflare (a LAN client can reach nginx directly and could forge it, and the LAN is trusted); and the HMAC, which is what authorises a delivery.

### 5.2 Signature

Apple sends `x-apple-signature: hmacsha256=<hex>`, the HMAC-SHA256 hex digest of the **raw request body** keyed with the webhook secret. Verification:

1. Read the header (case-insensitive). Missing → `missing`.
2. It MUST match `^hmacsha256=([0-9a-fA-F]{64})$` after stripping surrounding whitespace; else `malformed`.
3. `expected = hmac.new(secret.encode("utf-8"), raw_body, hashlib.sha256).hexdigest()`, over the bytes exactly as received (before any JSON parsing).
4. `hmac.compare_digest(expected, given.lower())`; false → `mismatch`.

Apple's documented vector is a unit test: secret `This is my secret`, body `Hello, World!` → `7f062172b01cb00b53ca068614674a3d982a34062a0f5d37687d5e3377e54657`. The secret MUST NOT be logged.

### 5.3 Background ingest

Step 6 adds `ingest(kind, asc_id, event_id=…)` to FastAPI's `BackgroundTasks`, so it runs after the 200 is sent (Apple's timeout and retry policy are undocumented). The task opens its own session (`get_sessionmaker()`), uses the process-wide `AscClient`, and catches every exception: it logs `feedback.fetch_failed` (`asc_id`, `kind`, `stage`, `http_status`, `error`) and never raises. There is no in-process retry: reconcile is the retry.

**Idempotency:** a redelivery (same event id) or a second event for the same `asc_id` is a duplicate by `asc_id` (§4.1 step 1, plus the unique constraint). The event id is kept on the row for tracing, not used as a key.

**Replay throttle:** a correctly signed body can be replayed by whoever captured it (TLS makes capture unlikely). Replays of a stored submission are free (`duplicate`); for an `asc_id` that is absent or `partial`, the route schedules at most one ingest per `asc_id` per 60 s (an in-process dict of last-scheduled times, pruned when it passes 1000 entries) and otherwise answers `{"status": "accepted"}` without scheduling. The throttle is per process, which is enough for the single backend replica; the per-submission lock (§4.1) still serialises across processes. An ingest only ever fetches the named submission from Apple, so a replay can't inject content.

## 6. Reconcile job [be]

`backend/app/services/feedback/sources/testflight/reconcile.py`.

### 6.1 Scheduling and locking

- A separate asyncio task, `quickr-feedback-reconcile`, with its own lifespan, `feedback.reconcile.lifespan`, combined in `main.py` after `scheduler.lifespan` and before the MCP app's. It is independent of the due-reminder scheduler (`services/scheduler.py`), whose tick it MUST NOT lengthen.
- It runs when `scheduler_enabled` is true **and** ingest is configured (§7). The first run is 30 s after startup, then every `feedback_reconcile_interval_seconds` (default **600**). Errors are logged (`feedback.reconcile_failed`, with the traceback) and never stop the loop.
- **Lock:** a session-level `pg_try_advisory_lock(0x716B7203)` on a dedicated connection held for the run and unlocked in `finally`. A busy lock skips the run (another replica has it). The id is new: `0x716B7201` is the due-reminder scheduler's tick lock and `0x716B7202` is the feed writer's (`FEED_LOCK_ID`, which every mutation takes, so holding it for a run would block every write, feedback PATCH included). Not a transaction-scoped lock either: a run makes network calls for minutes, and no transaction may stay open across them.
- **Requested runs:** `request_run()` wakes the loop early (an `asyncio.Event`), at most once per 60 s; the webhook uses it when `by_id_include_supported` is false (§3.2).

### 6.2 One run

A run keeps a set `attempted` of the `asc_id`s it has ingested or retried, so no row is tried twice in one run. For each kind (screenshots, then crashes):

1. List newest first (§3.2), page by page.
2. For each item not in `attempted`: unknown `asc_id` → `ingest(resource=item)`, except that (once the backfill boundary of §6.3 is set; never during the first full sweep) an item with no `feedback_webhook_events` row and a `createdDate` later than `run_started_at − 10 min` (the **grace**, for a delivery still in flight) is **deferred** to the next run, untouched; `partial` → retry (§4.4); `complete`/`failed` → known. Add it to `attempted` (unless known or deferred).
3. **Incremental stop:** after the page on which an item is known **and** its `createdDate` is older than `now − 48 h` (the overlap window), or when there is no `links.next`.

The overlap means everything from the last 48 hours is re-listed on every run (one or two cheap list calls), so a submission whose webhook ingest failed before storing anything is picked up within one interval.

**Full sweep:** the first run after startup, and then the first run after each 24 hours since the last completed full sweep (kept in `app_settings` under `feedback.last_full_sweep_at`), skips the incremental stop and walks every page, up to 400 pages (20,000 items; beyond that it logs `feedback.reconcile_capped` and the history past the cap is not imported: a deliberate limit, far above what trackR's few testers produce). This catches anything older than the window that was missed (a long outage, a failed fetch before the row existed). **First run (backfill)** is simply the first full sweep: with an empty table everything is unknown and imported.

Then retry the `partial` rows of both kinds that are not in `attempted` (`ingest_attempts < 10`, oldest `submitted_at` first, at most 20 per run).

A 429 or auth error stops the run (both kinds) at once, and a stopped full sweep doesn't count as completed. A run ends with `feedback.reconcile_found` (§6.3), then `feedback.reconcile_finished` (`full_sweep`, `listed`, `ingested`, `retried`, `deferred`, `failed`, `pages`, `duration_ms`, `success`). At about 12 list calls an hour, plus one sweep a day and one call per new item, it stays far below Apple's 3500 an hour.

### 6.3 Missed deliveries

The owner wants to know when reconcile finds feedback the webhook didn't deliver. All state below lives in Postgres (`app_settings` and the `feedback` row), so restarts change nothing.

- **Webhook expected:** the webhook secret is configured (§7) **and** `app_settings["feedback.webhook_active_since"]` is set. The webhook route sets that key, once, to the time of the first delivery whose signature verified (a ping included).
- **Backfill boundary:** `app_settings["feedback.backfill_completed_at"]`, set when the first full sweep (§6.2) completes. Until it is set, **nothing is ever classed as missed**, whatever the order of registration, ping and first run.
- **Missed item:** when reconcile stores a **new** row (not a retry), inside the store transaction (§4.1 step 6) it sets `missed_delivery = true` if all hold: the webhook is expected, the backfill boundary is set, `submitted_at >= max(webhook_active_since, backfill_completed_at)`, and no `feedback_webhook_events` row exists for the `asc_id` (read in that same transaction). The grace (§6.2 step 2) means the item is at least 10 minutes old; a delivery later than that is reported as a miss, which is the intent (a webhook that slow is not doing its job).
- An item the webhook announced but whose ingest failed (and that reconcile then stored) is **not** a miss: the delivery worked. It shows as a fetch failure (§8.2).
- **Counting:** when a run completes, one transaction runs `UPDATE feedback SET missed_counted_at = now() WHERE missed_delivery AND missed_counted_at IS NULL RETURNING asc_id`; the rows returned are the run's `missed`. Every miss is counted exactly once, by the first completed run after it was stored, so a miss stored by a run that later failed is counted by the next completed run, never lost. Each counted miss also adds 1 to the persisted counter `feedback.missed_items_total` (§8.2).
- **Streak:** `app_settings["feedback.reconcile_missed_streak"]`. A completed run sets it to `streak + 1` when `missed >= 1`, else 0. A failed or stopped run sets it to **0** (it didn't establish a miss, and `QuickrFeedbackReconcileFailing` covers failing runs), so the streak only counts runs that each completed and each found a miss.

Every run, completed or not, logs:

```
feedback.reconcile_found found=2 missed=1 missed_asc_ids=AG1fQ4ZrmjbT6owipICGlzQ webhook_expected=true backfill_done=true streak=1 full_sweep=false success=true
```

`found` counts new rows the run stored, `missed` as above, and `missed_asc_ids` lists up to 20 (comma-separated). The same values go to the metrics file (§8.2).

## 7. Configuration [be]

New fields on `Settings` (`app/config.py`, prefix `QUICKR_`):

| env | type | default | meaning |
| --- | --- | --- | --- |
| `QUICKR_ASC_KEY_ID` | str | unset | the API key's id (10 characters) |
| `QUICKR_ASC_ISSUER_ID` | str | unset | the issuer id (a UUID) |
| `QUICKR_ASC_KEY_P8` | str | unset | the `.p8` PEM (literal `\n` escapes allowed, as for APNs) |
| `QUICKR_ASC_KEY_P8_FILE` | str | unset | a path to the `.p8` instead (what production uses: `/run/secrets/quickr/asc.p8`) |
| `QUICKR_ASC_APP_ID` | str | unset | Apple's numeric app id (the list endpoints and the webhook script need it) |
| `QUICKR_ASC_WEBHOOK_SECRET` | str | unset | the shared HMAC secret |
| `QUICKR_FEEDBACK_RECONCILE_INTERVAL_SECONDS` | float | 600 | §6.1 |
| `QUICKR_FEEDBACK_METRICS_DIR` | str | unset | where to write `quickr_feedback.prom` (§8.2); unset writes nothing (dev, tests) |

- **Ingest is configured** when the key id, the issuer id, a key (inline or file) and the app id are all set. The **webhook** additionally needs the secret.
- **Disabled when unset:** with none of them set, nothing logs and nothing runs: the webhook answers 503 `feedback_disabled` and reconcile doesn't start. Dev, test and CI stacks need no Apple key.
- **Partly set** (some of the ingest four, or a secret without them): log a warning once at startup, `feedback.config_incomplete` with which names are missing (never values); treated as unset.
- **Bad key** (unreadable file, not a P-256 PKCS#8 PEM): log an error once, `feedback.config_invalid`; treated as unset.
- The read endpoints (REST, MCP) never depend on configuration: they read Postgres.

## 8. Logs, metrics and alerts [be] [iaac]

### 8.1 Log events

The backend logs plain text today, and the Loki rules match text. Feedback lines therefore start with a stable **event name**, followed by `key=value` pairs, and pass the same fields as `extra={"event": …, …}` so a future JSON formatter emits them as fields (the owner's JSON-logs standard) without changing the rules, which match the event name:

```
feedback.ingested asc_id=AD8JvKbr0BK0Cj9OnM6WO6I kind=screenshot screenshots=2 source=webhook state=complete duration_ms=1840
```

| event | level | fields |
| --- | --- | --- |
| `feedback.webhook_received` | info | `event_id`, `event_type`, `asc_id`, `cf_connecting_ip` |
| `feedback.webhook_ping` | info | `event_id`, `event_type`, `cf_connecting_ip`, `client_ip` |
| `feedback.webhook_ignored` | info | `event_id`, `event_type`, `cf_connecting_ip` |
| `feedback.signature_rejected` | warning | `reason`, `cf_connecting_ip`, `bytes` |
| `feedback.ingested` | info | §4.1 step 7 |
| `feedback.ingest_partial` | warning | as `ingested`, plus `error` |
| `feedback.fetch_failed` | warning | `asc_id`, `kind`, `stage` (`submission`, `list`, `crash_log`, `app_version`, `screenshot`, `map`), `http_status`, `error` |
| `feedback.auth_failed` | error | `status` |
| `feedback.rate_limited` | warning | `remaining` |
| `feedback.reconcile_found` | info (warning when `missed > 0`) | §6.3 |
| `feedback.reconcile_finished` | info | §6.2 |
| `feedback.metrics_write_failed` | warning | `error` |
| `feedback.reconcile_failed` | error | traceback |
| `feedback.reconcile_capped` | warning | `kind`, `pages` |
| `feedback.unexpected_field` | warning | `field` |
| `feedback.config_incomplete` | warning | `missing` |
| `feedback.config_invalid` | error | `error` (no key material) |

### 8.2 Metrics for monitoring

quickR exports no scrape endpoint; its existing Prometheus signal is a **textfile-collector file** (the nightly dump's `quickr_pgdump.prom`, read by the guest's Alloy). Feedback follows the same convention, which is also what makes the alerts testable with promtool.

When `QUICKR_FEEDBACK_METRICS_DIR` is set, the backend writes `quickr_feedback.prom` there: at startup, after every reconcile run (completed or not), after a counter changes (debounced: at most once per 10 s, always followed by a trailing write), and as a heartbeat every 5 minutes. Each write goes to a temporary file in the same directory (`.quickr_feedback.prom.<pid>`), mode 0644, then `os.replace` onto the final name, so the collector never reads a half-written file. A failed write logs `feedback.metrics_write_failed` (warning) and is retried at the next trigger; it never affects ingest. Every value is read from Postgres at write time, so the file is a view of persisted state, not of process memory.

| metric | type | source | meaning |
| --- | --- | --- | --- |
| `quickr_feedback_metrics_written_timestamp_seconds` | gauge | clock | when this file was written (the heartbeat) |
| `quickr_feedback_ingest_configured` | gauge | settings | 1 when ingest is configured (§7), else 0 |
| `quickr_feedback_webhook_expected` | gauge | §6.3 | 1 when the webhook is expected |
| `quickr_feedback_backfill_completed` | gauge | §6.3 | 1 once the first full sweep completed |
| `quickr_feedback_reconcile_last_run_timestamp_seconds` | gauge | `app_settings["feedback.last_run"]` | when the last run ended; 0 before the first |
| `quickr_feedback_reconcile_last_run_success` | gauge | same | 1 if the last run completed, 0 if it failed or stopped |
| `quickr_feedback_reconcile_last_run_found` | gauge | same | new rows the last run stored |
| `quickr_feedback_reconcile_last_run_missed` | gauge | same | missed items the last run counted |
| `quickr_feedback_reconcile_missed_consecutive_runs` | gauge | §6.3 streak | consecutive completed runs that each counted a miss |
| `quickr_feedback_missed_items_total` | counter | `app_settings` | missed items ever counted |
| `quickr_feedback_fetch_failures_total` | counter | `app_settings` | `feedback.fetch_failed` events ever |
| `quickr_feedback_signature_rejections_total` | counter | `app_settings` | `feedback.signature_rejected` events ever |
| `quickr_feedback_auth_failures_total` | counter | `app_settings` | `feedback.auth_failed` events ever |
| `quickr_feedback_partial_items` | gauge | `feedback` | rows in `partial` state |

`feedback.last_run` is one JSON value (`{ended_at, success, found, missed}`) written at the end of every run. The four counters are persisted in `app_settings` (incremented with `UPDATE … SET value = (value::bigint + 1)::text` in a short transaction of their own, created at 0), so they only ever increase, survive restarts, and lose nothing between scrapes; they reset only with the database. Each metric gets `# HELP` and `# TYPE` lines and one label, `source="testflight"` (Alloy adds `instance` and `job`, `integrations/unix` like `quickr_pgdump.prom`; the alert selectors of §8.3 match with or without it, so their semantics don't change). Without a metrics dir (dev, tests, CI) nothing is written and nothing else changes.

### 8.3 Alerts [iaac]

Prometheus rules on these series, in the existing `quickr` group of `024-quickr/main.yml` (beside `QuickrBackupFailed`; same `config_alerts` shape), each with promtool cases in `tests/quickr_alerts_test.yml`, which `maintenance/test_alerts.yml` runs:

Every selector below carries `{instance="quickr", job="integrations/unix"}` (written `{Q}`); conditions joined with `and on(instance)` aggregate their right-hand side with `max by (instance)`, so a duplicate series can't make the match many-to-many.

| alert | severity | expr | for |
| --- | --- | --- | --- |
| `QuickrFeedbackWebhookMissed` | warning | `increase(quickr_feedback_missed_items_total{Q}[30m]) > 0` | 0m |
| `QuickrFeedbackWebhookMissedRepeatedly` | critical | `quickr_feedback_reconcile_missed_consecutive_runs{Q} >= 3` | 0m |
| `QuickrFeedbackFetchFailing` | warning | `increase(quickr_feedback_fetch_failures_total{Q}[1h]) >= 3` | 0m |
| `QuickrFeedbackSignatureRejected` | warning | `increase(quickr_feedback_signature_rejections_total{Q}[1h]) >= 5` | 0m |
| `QuickrFeedbackAuthFailing` | warning | `increase(quickr_feedback_auth_failures_total{Q}[1h]) > 0` | 0m |
| `QuickrFeedbackReconcileFailing` | warning | `quickr_feedback_reconcile_last_run_success{Q} == 0 and on(instance) max by (instance) (quickr_feedback_ingest_configured{Q}) == 1` | 30m |
| `QuickrFeedbackReconcileStale` | warning | `(time() - quickr_feedback_reconcile_last_run_timestamp_seconds{Q}) > 2700 and on(instance) max by (instance) (quickr_feedback_ingest_configured{Q}) == 1` | 5m |
| `QuickrFeedbackMetricsStale` | warning | `(time() - quickr_feedback_metrics_written_timestamp_seconds{Q}) > 1800` | 0m |
| `QuickrFeedbackNotConfigured` | warning | `quickr_feedback_ingest_configured{Q} == 0` | 1h |
| `QuickrFeedbackMetricsMissing` | warning | `absent(quickr_feedback_ingest_configured{Q}) and on() (up{instance="quickr", job="integrations/unix"} == 1)` | 1h |

Why each shape:

- **Missed (warning)** is on the persisted counter, not on the last-run gauge, so a later clean run overwriting the gauge before a scrape can't hide a miss; it resolves 30 minutes after the last counted miss. No separate `webhook_expected` condition is needed: the counter only moves when the webhook is expected and the backfill is done (§6.3), which is also why **the backfill can never fire it**.
- **Missed repeatedly (critical)** reads the streak, which only counts consecutive completed runs that each found a miss (§6.3).
- **Metrics stale** catches a dead backend or a failing file write (the collector would keep serving the old file): the heartbeat stops moving. **Metrics missing** follows `QuickrBackupNeverRecorded`: it only fires while the guest's own exporter is up, so a down guest is `QuickrGuestDown`'s job, not this one's.

N = 3 consecutive runs (30 minutes at the default interval) for the critical alert: one or two misses can be a blip at Apple, three in a row means the webhook path (Access, tunnel, HMAC secret, registration) is broken. The warning fires on every run with a miss and resolves at the next run without one. Each annotation names the log event to query (`feedback.reconcile_found`, `feedback.fetch_failed`, …) and the runbook in `docs/hosting/testflight-feedback.md`.

Promtool cases, at least: `missed_items_total` +1 → warning, flat for 31 min → resolved; flat → silent; streak 2 → silent, 3 → critical, back to 0 → resolved; fetch failures +3 within an hour → fires, +2 → silent, a counter reset (restart) alone → silent; signature rejections +5 → fires; last-run success 0 for 20m → silent, 40m → fires; last-run timestamp 46 min old → stale (and silent when not configured); heartbeat 31 min old → metrics stale; not configured for 2h → fires; no series for 2h with `up == 1` → missing, with `up == 0` → silent. Use the real labels (`instance="quickr", job="integrations/unix"`) in every input series, and add one duplicate-series case (a second `job`) to prove the `max by` matching.

## 9. REST API [be]

New module `backend/app/schemas/feedback.py`; routes in `api/routes.py` under a `# --- feedback` section, tag `feedback`, on `router` (so the client-version gate applies to them exactly as to every other client route). Service functions in `backend/app/services/feedback/queries.py`. Auth: none in the app, as for every route (Access does it).

### 9.1 Endpoints

| operationId | method and path | answer |
| --- | --- | --- |
| `listFeedback` | `GET /api/v1/feedback` | `FeedbackPage` |
| `getFeedback` | `GET /api/v1/feedback/{feedback_id}` | `FeedbackOut`; 404 `not_found` |
| `updateFeedback` | `PATCH /api/v1/feedback/{feedback_id}`, body `FeedbackUpdate` | `FeedbackOut`; 404 `not_found`; 422 |
| `getFeedbackScreenshot` | `GET /api/v1/feedback/{feedback_id}/screenshots/{index}` | the image bytes; 404 `not_found` |

The path parameters are named exactly `feedback_id` (UUID) and `index` (int ≥ 0): the iOS endpoint table compares templates with `openapi.json` verbatim. There is no separate crash-log endpoint: `include=crash_log` returns it (§9.2).

`listFeedback` query parameters:

| param | type | default | meaning |
| --- | --- | --- | --- |
| `include` | repeated `FeedbackInclude` | none | §9.2 |
| `status` | repeated `FeedbackStatus` | all | any of them |
| `source` | `FeedbackSourceName` | all | one source |
| `kind` | `FeedbackKind` | both |  |
| `build` | str, ≤ 64 | any | `build_number` exactly |
| `since` | `AwareDatetime` | none | `submitted_at >= since` |
| `cursor` | str, ≤ 200 | none | from the previous page's `next_cursor` |
| `limit` | int, 1–200 | 50 |  |

`getFeedback` takes `include` the same way. Repeated means `?include=device&include=build` (FastAPI's list query; hey-api's default array serialisation; iOS sends one query item per value). An unknown value is a 422 `invalid_request` with the location `["query", "include", i]`.

### 9.2 Field selection (`include`)

Every response item has the **basics**, always:

- `id` (UUID), `source` (`FeedbackSourceName`), `kind`, `submitted_at`, `status`;
- `summary`: the first non-blank line of `comment`, stripped, cut to 140 code points with `…` appended when cut; `""` when there is no comment.

Every other field belongs to exactly one **group**. A group's key is **always present**; it is `null` unless the group was requested, and an object (a list for `screenshots`) when it was. The rule and the groups are identical for list, get, and MCP.

| group | value when included |
| --- | --- |
| `comment` | `FeedbackComment {text: str \| null}` |
| `device` | `FeedbackDevice {model, family, platform, app_platform, os_version, architecture, locale, time_zone, connection_type, paired_apple_watch: str \| null; battery_percent, screen_width_pt, screen_height_pt: int \| null; app_uptime_ms, disk_bytes_available, disk_bytes_total: int \| null}` |
| `build` | `FeedbackBuild {app_version, build_number, bundle_id: str \| null}` |
| `reporter` | `FeedbackReporter {email, first_name, last_name: str \| null}` |
| `triage` | `FeedbackTriage {note: str \| null, issue_url: str \| null, updated_at: datetime}` |
| `screenshots` | `list[FeedbackScreenshot]`, by `index` (empty for crashes) |
| `crash_log` | `FeedbackCrashLog {text: str \| null, truncated: bool}` (`text` null for screenshots, or when Apple no longer had it) |
| `ingest` | `FeedbackIngest {source_id: str, received_at: datetime, ingest_state, ingest_error: str \| null, webhook_event_id: str \| null}` |
| `source_data` | `dict[str, Any]`: the stored `source_data`, whose shape depends on `source` (TestFlight: §4.2) |
| `all` | shorthand for every group **except `source_data`** |

`FeedbackScreenshot = {index: int, available: bool, url: str | null, width: int | null, height: int | null, content_type: str | null, byte_size: int | null, error: "too_large" | "unsupported_type" | "download_failed" | null}`. `url` is the path `/api/v1/feedback/{id}/screenshots/{index}` (same origin; iOS resolves it against the server URL), null when not `available`.

### 9.3 Schemas

```python
FeedbackSourceName = Literal["testflight"]
FeedbackKind = Literal["screenshot", "crash"]  # extensible per source
FeedbackStatus = Literal["new", "triaged", "done", "wontfix"]
FeedbackInclude = Literal[
    "comment", "device", "build", "reporter", "triage", "screenshots", "crash_log", "ingest", "source_data", "all"
]
FeedbackIngestState = Literal["complete", "partial", "failed"]

class FeedbackOutModel(StrictModel):
    # Output models keep strings exactly as stored: comments, notes and crash logs are not stripped.
    model_config = ConfigDict(str_strip_whitespace=False)

class FeedbackOut(FeedbackOutModel):
    id: UUID
    source: FeedbackSourceName
    kind: FeedbackKind
    submitted_at: datetime
    status: FeedbackStatus
    summary: str
    comment: FeedbackComment | None = None
    device: FeedbackDevice | None = None
    build: FeedbackBuild | None = None
    reporter: FeedbackReporter | None = None
    triage: FeedbackTriage | None = None
    screenshots: list[FeedbackScreenshot] | None = None
    crash_log: FeedbackCrashLog | None = None
    ingest: FeedbackIngest | None = None
    source_data: dict[str, Any] | None = None

class FeedbackPage(FeedbackOutModel):
    items: list[FeedbackOut]
    next_cursor: str | None = Field(description="Pass as `cursor` for the next page; null on the last.")

class FeedbackUpdate(StrictModel):            # input: StrictModel strips whitespace, as for entry notes
    status: FeedbackStatus | SkipJsonSchema[None] = None   # absent = unchanged; schema: not nullable
    note: str | None = Field(None, max_length=4000)        # absent = unchanged; null or "" clears
    issue_url: str | None = Field(None, max_length=2048)   # absent = unchanged; null clears; http(s) only

    @field_validator("status", mode="before")
    @classmethod
    def _status_not_null(cls, v: object) -> object:
        # Runs only for a value that was sent (validate_default is off): an explicit null is a 422.
        if v is None:
            raise field_error("status", "status can't be null; omit it to leave it unchanged")
        return v
```

All group models derive from `FeedbackOutModel` (strict, but **not** whitespace-stripping) with every field declared without a default (required, nullable where shown). `source_data` is a free-form object. With `json_schema_serialization_defaults_required`, every key of `FeedbackOut` is required in the output schema, so the generated TypeScript types are non-optional and the iOS "every key present" fixture test (`FixtureCoverageTests.responseMissingAnyKeyFailsToDecode`) holds. Responses MUST serialise every key, `null` included (never `exclude_none`).

Queries load only what the request needs: the list selects the `feedback` columns, and when `screenshots` is requested, one extra query selects `feedback_id, position, width, height, content_type, byte_size, error, data IS NOT NULL` for the page's ids. `crash_log` is one extra query on `feedback_crash_logs` for the page's ids. Nothing ever selects `feedback_screenshots.data` except the image endpoint.

### 9.4 Pagination

Keyset, newest first: `ORDER BY submitted_at DESC, id DESC`. The existing list pages are offset pages (`TopicPage`, `EntryPage`: `items`, `total`, `limit`, `offset`); feedback uses a cursor because new items arrive at the head, which would shift an offset between pages. The page keeps the `items` name.

`next_cursor` is opaque to clients (str, ≤ 200 chars): the server encodes `base64url(json.dumps([submitted_at.isoformat(), str(id)]))` without padding, and the next page takes rows strictly after that position. It is null when fewer than `limit + 1` rows remained (the server reads `limit + 1` to know). A cursor that doesn't decode is a 422 `invalid_request` at `["query", "cursor"]`. Filters aren't encoded: a client MUST send the same filters with each cursor.

### 9.5 `updateFeedback` (PATCH)

- Applies only the fields present in the body (`model_fields_set`). `status: null` → 422. `note` of `""` is stored as null. `issue_url` MUST start with `http://` or `https://` and contain no whitespace (422 `invalid_request` at `["body", "issue_url"]` otherwise). An empty body `{}` is valid and changes nothing.
- Answers `FeedbackOut` with the basics and `triage` filled (other groups null). `updated_at` moves only when something changed.
- Runs as a feed `writer` (`app.services.feed.writer`), takes `dependencies=[ExpectIdentity]`, and writes **no** `change_log` row. The writer gives it the F10 precondition check like every other mutation, which the iOS request golden replay relies on (§12.4). Feedback is still not part of the feed.
- **Nothing else sets `issue_url`.** Ingest, reconcile and any future automation MUST NOT write it (owner decision 2).

### 9.6 `getFeedbackScreenshot` (image bytes)

- 200 with the stored bytes; `Content-Type` the stored `content_type` (always one of the four image types of §4.3); `Content-Length`; `Cache-Control: private, max-age=31536000, immutable` (stored bytes are never replaced, §4.1 step 6, and only the authenticated user may cache them); `ETag: "<sha256>"`; `X-Content-Type-Options: nosniff`; `Content-Security-Policy: default-src 'none'; sandbox`; `Content-Disposition: inline; filename="feedback-<id>-<index>.<png|jpg|heic|webp>"`.
- **Serving boundary:** the bytes are only ever served with an `image/*` type, `nosniff` and a sandboxing CSP, so a polyglot or malformed file that passed the signature check is never interpreted as a document or script on trackR's origin. The backend doesn't decode or validate image structure (no imaging dependency); a client's image decoder sees the bytes as Apple served them, as it would from Apple's own CDN.
- `If-None-Match` equal to the ETag → 304 with the same `ETag` and `Cache-Control`, no body.
- 404 `not_found` for an unknown feedback id, an unknown index, or a screenshot that isn't `available` (the detail says which), with `Cache-Control: no-store` (a later retry may fill it). No new problem code, so the iOS `Problem` enum needs no change.
- OpenAPI: `responses={200: {"content": {"image/png": {"schema": {"type": "string", "format": "binary"}}, "image/jpeg": {…}, "image/heic": {…}, "image/webp": {…}}}}`, `response_class=Response`.
- The response is read in one query by primary key. Images are not gzip-compressed in practice (already compressed), and the GZip middleware is left as it is.

### 9.7 Contract artefacts the backend WP regenerates

`openapi.json` (`make openapi`), `frontend/src/client` (`make client`, generated code only) and `shared/fixtures/api` (`make vectors`): `test_api_fixtures.py` records `listFeedback` (default basics), `listFeedback.include_all` (`include=all`, two items, one of each kind, one partial screenshot), `getFeedback` (`include=all`), `getFeedback.source_data` (`include=source_data`), `getFeedback.not_found`, `updateFeedback` and `updateFeedback.invalid_request`. Rows are seeded through the real ingest with the fake ASC client (§14.1); the normaliser adds `received_at` to `DB_CLOCK_KEYS` and the feedback paths (items, `triage`, `ingest`) to the record paths, and server-generated feedback ids are renumbered like the other UUIDs. `getFeedbackScreenshot` gets no fixture (not JSON): it joins `UNCOVERED_OPERATIONS` with the reason "image bytes, not JSON: the clients load them as images and never decode them".

`test_request_goldens.py` gets `NO_GOLDEN_YET = {"updateFeedback": "the iOS WP adds it (feedback.md §12.4)"}`.

`make check` (backend and frontend; `check-ios` is separate) is green after FB-BE. `make check-ios`'s contract tests are not, until FB-IOS (§15).

## 10. MCP [be]

In `backend/app/mcp_server.py`, sharing `services/feedback/queries.py` and the §9 models.

| tool | parameters | returns |
| --- | --- | --- |
| `list_feedback` | `status: list[FeedbackStatus] \| None = None`, `source: FeedbackSourceName \| None = None`, `kind: FeedbackKind \| None = None`, `build: str \| None = None`, `since: AwareDatetime \| None = None`, `include: list[FeedbackInclude] = []`, `cursor: str \| None = None`, `limit: int = 20` (1–200; **1–10 when `include` has `screenshots` or `all`**, else a ToolError) | `ToolResult` whose `structured_content` is a `FeedbackPage` |
| `get_feedback` | `feedback_id: UUID`, `include: list[FeedbackInclude] = []` | `ToolResult` whose `structured_content` is a `FeedbackOut` |
| `update_feedback` | `feedback_id: UUID`, `status: FeedbackStatus \| None = None`, `note: str \| None = None`, `clear_note: bool = False`, `issue_url: str \| None = None`, `clear_issue_url: bool = False` | `FeedbackOut` (basics + triage) |

- `None` means unchanged; `clear_*` clears (the `clear_color` pattern of `update_topic`); a value together with its `clear_*` is a ToolError. The tool builds a `FeedbackUpdate` and calls the same service as the PATCH.
- `update_feedback`'s docstring MUST say: "Set `issue_url` only when the user asked you to link an issue in this conversation; never on your own."
- **Return shape:** both read tools are declared `@mcp.tool(output_schema=<Model>.model_json_schema(mode="serialization"))`, annotated `-> ToolResult`, and always return `ToolResult(structured_content=<model>.model_dump(mode="json"), content=[...])`. `content` starts with one `TextContent` holding that JSON. So the typed output is the same with or without images.
- **Images:** only when `include` has `screenshots` (or `all`): after the JSON, for each item in order and each of its `available` screenshots in index order, a `TextContent` label `feedback <id> screenshot <index> (<w>×<h>)` immediately followed by its `ImageContent` (`fastmcp.utilities.types.Image(data=…, format=…).to_image_content()`); the label is how a caller ties an image to its item. A HEIC image, or one over `MCP_IMAGE_MAX_BYTES = 5 * 1024 * 1024`, gets a label ending `not attached (<reason>): GET /api/v1/feedback/<id>/screenshots/<index>` and no image (MCP clients take PNG, JPEG, GIF and WebP). **Per call** at most `MCP_MAX_IMAGES = 10` images and `MCP_MAX_IMAGE_BYTES_TOTAL = 20 * 1024 * 1024` raw bytes are attached; the rest get the same "not attached (limit)" label.
- Errors go through `DomainErrorMiddleware` as today (`not_found` → "feedback … not found").

**INSTRUCTIONS** gains this paragraph (after the appearance paragraph):

```
Feedback arrives automatically from its sources (today `testflight`: testers' screenshots
with a comment, and crash reports). `list_feedback` returns the basics (id, source, kind,
submitted_at, status, summary); ask for more with `include` (comment, device, build, reporter,
triage, screenshots, crash_log, ingest, source_data, or all). `get_feedback` with include ["all"] shows one item in full, screenshots
attached as images. Triage with `update_feedback`: status new → triaged → done (or wontfix),
plus a note. Set `issue_url` only when the user asks you to link an issue.
```

## 11. PWA [pwa]

- **Routes** (lazy, in `router.tsx`): `/settings/feedback` (`FeedbackListPage`) and `/settings/feedback/:id` (`FeedbackDetailPage`), in `frontend/src/pages/feedback/`. `AppSettingsPage` gets a "Feedback" `Section` (icon: an existing one that fits, e.g. a message or bug icon from `Icon`) with a link "TestFlight feedback" to the list.
- **Client:** only the generated client (`listFeedbackInfiniteOptions`, `getFeedbackOptions`, `updateFeedbackMutation` from `src/client/@tanstack/react-query.gen.ts`). The PWA WP doesn't edit `openapi.json` or `src/client`; if they're stale it asks the backend WP, never regenerates them differently.
- **List:** `useInfiniteQuery({...listFeedbackInfiniteOptions({query: {include: ['build', 'device', 'screenshots'], limit: 30, status, kind}}), initialPageParam: {query: {}}, getNextPageParam: (p) => (p.next_cursor ? {query: {cursor: p.next_cursor}} : undefined)})`. The page param is the **object** form (`{query: {cursor}}`), which the generated helper merges into the request whatever scalar parameter it guessed (it maps a scalar to `offset` for the existing lists). Filters: a `Segmented` for status (All, New, Triaged, Done, Won't fix) and one for kind (All, Screenshots, Crashes), held in the URL query like the entry filters. Each row: a 56 px thumbnail (`<img src={screenshots[0].url} loading="lazy">`, `object-cover`, `rounded`, `bg-sunken`) or a crash icon; `summary` (or "No comment" in `text-muted`); a status `Badge`; `app_version (build_number)`; `device.model`; relative `submitted_at`. A "Load more" button for the next page, as on the entries page.
- **Detail:** `getFeedbackOptions({path: {feedback_id}, query: {include: ['all']}})`. Sections, top to bottom: the comment (full text, `whitespace-pre-wrap`); screenshots full width (each links to its URL in a new tab; an unavailable one shows its `error` in a `Banner`); for crashes, the crash log in a `<details>` with a monospace `<pre>` (`overflow-x-auto`, "truncated" note when so); **triage**: status `Segmented`, a note textarea and an issue URL field saved with a Save button (one PATCH with the changed fields; success toast; invalidates the list and the detail queries); a "metadata" `dl` (tester, build, device, OS, locale, connection, battery, uptime, disk, screen, received, ingest state when not complete).
- **Styling:** theme tokens only (`bg-paper`, `bg-surface`, `text-ink`, `text-muted`, `border-line`, `accent`, and the shared state tokens for badges): `new` uses the accent badge, `triaged` the info badge, `done` the ok badge, `wontfix` the muted badge.
- **Offline:** none in v1. Add `new RegExp(`^${API_PREFIX}/feedback(/|$)`)` to the service worker's `NO_CACHE` (screenshots are large and private), and `listFeedback`, `getFeedback` and `getFeedbackScreenshot` to `SKIP_OPERATIONS` in `api/persist.ts`. Offline, the pages show the usual error state.
- Images load with plain `<img>` tags: same origin, so the Access cookie goes with them; no client header is needed (absent means not checked).

## 12. iOS [ios]

### 12.1 Contract layer (QuickrData)

- `Contracts/FeedbackDTO.swift`: Codable DTOs mirroring §9.3 exactly (snake_case wire keys via the existing `WireCoding`), every key required, group fields optional and decoded with `decode` (not `decodeIfPresent`, so a missing key fails), mapped (`DomainConvertible`) to domain types `Feedback`, `FeedbackPage` and friends in `QuickrCore/Models/Feedback.swift`. `raw` decodes as `JSONValue?` (the existing `QuickrCore/Models/JSONValue.swift`) and is carried through as is; no screen shows it. `FixtureCoverageTests.optionalOnTheWire` gains the pattern `#"/raw/.+"#`: keys inside the free-form `raw` object are not required (the `raw` key itself is). `FeedbackUpdateDTO` encodes only the fields set (absent ≠ null; it needs a custom `encode(to:)`).
- `Endpoints`: `listFeedback` (`GET /api/v1/feedback`), `getFeedback` (`GET /api/v1/feedback/{feedback_id}`), `updateFeedback` (`PATCH /api/v1/feedback/{feedback_id}`, a mutation) and `getFeedbackScreenshot` (`GET /api/v1/feedback/{feedback_id}/screenshots/{index}`), all added to `Endpoints.all`.
- `ImageBody: WireResponse` beside `CSVBody` (raw bytes, `toDomain() -> Data`); `AnyEndpoint.hasJSONResponse` becomes false for both.
- `APIClient`: `listFeedback(statuses:kind:include:cursor:limit:)`, `getFeedback(id:include:)`, `updateFeedback(id:_:)`, `feedbackScreenshot(id:index:) -> Data`. `include` and `status` are one query item per value.

### 12.2 Session and loading

- `AppSession` gets `feedback: FeedbackService?`, built at bind next to `stats` with the same `sender` client (so requests carry the Access credentials, `X-QuickR-Client` and the level gate). Online only: no store tables, no outbox, no offline cache.
- `FeedbackService` (QuickrData): list pages, get, update, and screenshot bytes with an in-memory `NSCache` keyed `"<id>/<index>"` (cleared on server switch; nothing on disk).
- Not `AsyncImage`: it uses `URLSession.shared` without the Access headers. `FeedbackScreenshotView` (QuickrUI or the app) loads the bytes through `FeedbackService` and shows a `UIImage`, with a placeholder and an error state.

### 12.3 Screens

- **Settings:** a new section "TestFlight" before "About" in `SettingsView`, with `NavigationLink("Feedback") { FeedbackListView() }` (`accessibilityIdentifier("settings.feedback")`), shown only when a session is bound.
- **`FeedbackListView`** (`ios/App/Settings/Feedback/`): newest first, `include: [.build, .device, .screenshots]`, page size 30, loads the next page when the last row appears. A status filter menu in the toolbar (All, New, Triaged, Done, Won't fix). Rows: thumbnail (first screenshot, 44 pt, or an SF Symbol for crashes), `summary`, status capsule, `app_version (build_number)`, device model, relative date. Pull to refresh. Empty and offline states with the app's standard components.
- **`FeedbackDetailView`**: `include: [.all]`. The comment, screenshots (full width, tap for a zoomable full-screen view), the crash log in a `DisclosureGroup` with monospace text and a Copy button, metadata (`LabeledContent` rows), the note and the issue link (read-only; the link opens in Safari). **Status** is a `Picker` (menu style); changing it sends one PATCH `{status}`, shows progress, and rolls back with an error toast on failure. iOS edits only the status in v1.
- Styling: the app's theme (`.qr` colours and fonts, `qrPaperBackground()`), like the other Settings screens.

### 12.4 Tests and goldens

- The backend's API fixtures (§9.7) decode through the new DTOs automatically (`FixtureCoverageTests`).
- A request golden for `updateFeedback`: a new case in `RequestGoldenTests` (`APIClient.updateFeedback(id: 00000000-0000-4000-8000-0000000000f1, FeedbackUpdateDTO(status: .triaged))`), written by `QUICKR_UPDATE_VECTORS=1 swift test --filter RequestGolden` in `ios/QuickrKit` to `shared/fixtures/requests/updateFeedback.json` (never by hand). In `backend/tests/test_request_goldens.py` the iOS WP then removes `updateFeedback` from `NO_GOLDEN_YET`, adds `"updateFeedback": 200` to `EXPECTED`, and adds a `SETUP` entry that inserts a `feedback` row with that id (via the ORM, no ingest), so the replay gets 409 `server_mismatch` with the placeholder identity and 200 with the real one.
- Unit tests (Swift Testing, `QuickrDataTests`): query items for `include`/`status`/`cursor`; `FeedbackUpdateDTO` encodes only set fields; `getFeedbackScreenshot` sends the Access headers (fake transport) and returns the bytes; `FeedbackService` paging stops at `next_cursor == nil`; the image cache.

## 13. IaaC [iaac]

Plays in `/Users/richie/code/IaaC`; the role `richard_lynch.services.service_quickr` lives in the `ansible-collection-services` repo (its `meta/argument_specs.py` generates the defaults).

### 13.1 Secrets and settings

| what | where | how it gets there |
| --- | --- | --- |
| the `.p8`, key id, issuer id | 1Password `service/quickr/asc-api-key` (item id `mny6wooli3iwi5daaa3ws56gju`, vault `Ansible-Homelab-Secrets`), fields `credential` (the `.p8` PEM), `key_id`, `issuer_id` (and `role`, informational) | **already stored** (2026-12-03); the deploy play reads all three fields from the item, by item id, so key id and issuer id are never copied into host_vars |
| the webhook secret | 1Password `service/quickr/asc-webhook-secret`, field `password` | generated by the same `ensure` mechanism as `service/quickr/postgres-password` (≥ 48 random alphanumerics) |
| app id | `inventories/host_vars/quickr.yml`: `quickr_asc_app_id: "6825448752"` | an identifier, not a secret |

The deploy play reads both items (`onepassword_cached`, the same quote-stripping as the APNs key) and passes `quickr_asc_key_id`, `quickr_asc_issuer_id`, `quickr_asc_private_key` and `quickr_asc_webhook_secret` to the role. The role:

- adds the five variables to `argument_specs.py` (empty defaults) and an all-or-nothing gate like `_quickr_apns_enabled` (half-configured fails the play, naming what's missing; the key must be a PKCS#8 PEM);
- writes the key to `{{ quickr_config_dir }}/secrets/asc.p8` (0440, group-owned by the backend's uid, like `apns.p8`);
- renders into `settings.j2`, when enabled: `QUICKR_ASC_KEY_ID`, `QUICKR_ASC_ISSUER_ID`, `QUICKR_ASC_KEY_P8_FILE=/run/secrets/quickr/asc.p8`, `QUICKR_ASC_APP_ID`, `QUICKR_ASC_WEBHOOK_SECRET`, and always `QUICKR_FEEDBACK_METRICS_DIR=/run/quickr-metrics`;
- **metrics file (§8.2):** creates `{{ quickr_config_dir }}/metrics` (0755, owned by the backend's uid), bind-mounts it read-write into the backend at `/run/quickr-metrics`, and links `{{ quickr_backup_metrics_dir }}/quickr_feedback.prom` → `{{ quickr_config_dir }}/metrics/quickr_feedback.prom` (a symlink, so the backend never needs write access to the collector directory, and its atomic rename stays inside its own directory). The WP MUST confirm on the guest that Alloy's textfile collector follows the link (the series appear in Prometheus); if it doesn't, use a systemd `.path` unit whose service copies the file to a temporary name in the collector directory and renames it over `quickr_feedback.prom` (atomic), copies once at boot, and removes the target when the source is gone (stale content is caught by the heartbeat alert, `QuickrFeedbackMetricsStale`); say so in the PR.

**Key choice (decided):** the existing Team key `269M6QBDLK`, role **Admin**, already in 1Password. Admin can both read feedback and create webhooks (creating webhooks needs Account Holder, Admin or App Manager). A narrower key can come later; the backend only needs the item's fields.

### 13.2 Access path app

`playbooks/01-homelab/02-platform-services/007-cloudflare/11_access_bypass_quickr_asc_webhook.yml`, modelled on `10_access_bypass_quickr_aasa.yml` (dry run by default, `cf_asc_webhook_apply=true` to act; hard gates; read-back verify), but with an **app-specific** policy as in `manual/04_uptime_ext_lan_bypass.yml`, not the shared `Wide Open`:

- app `quickr-asc-webhook-bypass`, `type: self_hosted`, domain and `self_hosted_domains` exactly `quickr.bahumia.com/api/v1/webhooks/app-store-connect`, created with no policies;
- then `POST /accounts/{acct}/access/apps/{id}/policies`: name `apple-asc-webhooks`, `decision: bypass`, `precedence: 1`, `include: [{ip: {ip: "17.0.0.0/8"}}]`, nothing in `require`/`exclude`;
- hard gates before: the neighbours (`quickr.bahumia.com`, `quickr.bahumia.com/mcp`, the AASA app) and the wildcard app exist; after: exactly one app on that domain, exactly one policy, `decision == 'bypass'`, its include is exactly `[{ip: {ip: '17.0.0.0/8'}}]` (no `everyone`), neighbours and wildcard unchanged.
- **Fallback** (§13.5 only): `cf_asc_webhook_include=everyone` replaces the include with `[{everyone: {}}]`, and the play refuses it unless `cf_asc_webhook_everyone_approved=true` is also set (the owner's explicit go). The HMAC is then the only gate on that one path.

A request from outside 17/8 matches no policy on the path app, so Access refuses it; the more specific path app takes precedence over `quickr-service-auth` for that path only.

### 13.3 Off-network verify

`024-quickr/maintenance/verify_quickr_published.yml` gains three legs (same mechanics: off-network, `--resolve`, `cf-ray` required, no `-L`):

| leg | request | expect |
| --- | --- | --- |
| 10 | `POST /api/v1/webhooks/app-store-connect`, no credentials, body `{}` | refused by Access (the probe host is not in 17/8): **no** `X-QuickR-Server-Id` header. With the fallback: 401 `invalid_signature` **with** `X-QuickR-Server-Id` |
| 11 | `POST /api/v1/webhooks/app-store-connectx`, none | refused by Access (the bypass is that path only) |
| 12 | `GET /api/v1/webhooks/`, none | refused by Access |

### 13.4 Webhook registration

The backend WP ships `backend/scripts/asc_webhook.py` (in the image: the Dockerfile copies `scripts/`), using the app's `AscClient` and settings, printing one JSON object per command and never the secret:

Every command except `status` takes `--url URL` and acts on the app's webhook whose `url` equals it exactly (`GET /v1/apps/{app_id}/webhooks`); none or more than one match is an error (exit 2), except for `ensure`, which creates it when there is none.

- `status`: the app's webhooks (`id`, `url`, `enabled`, `eventTypes`).
- `ensure --url URL [--rotate-secret]`: none → `POST /v1/webhooks` with `{name: "trackR feedback", url, enabled: true, eventTypes: ["BETA_FEEDBACK_SCREENSHOT_SUBMISSION_CREATED", "BETA_FEEDBACK_CRASH_SUBMISSION_CREATED"], secret: QUICKR_ASC_WEBHOOK_SECRET}` and the `app` relationship → `{"action": "created", "id": …}`. Found with other `enabled`/`eventTypes` → `PATCH` → `"updated"`. Else `"unchanged"`. `--rotate-secret` also PATCHes `secret` to the current env value → `"updated"`. Apple never shows the secret back, so `ensure` can't detect a mismatch; the ping check below does.
- `ping --url URL`: `POST /v1/webhookPings` with the webhook relationship → `{"ping_id": …, "sent_after": <UTC time just before the call>}`.
- `deliveries --url URL [--since TIME] [--limit N]`: `GET /v1/webhooks/{id}/deliveries?include=event&fields[webhookEvents]=eventType,ping,payload,createdDate&limit=N` (with `filter[createdDateGreaterThanOrEqualTo]` when `--since` is given), each delivery joined to its included `webhookEvents` → one object per delivery: `id`, `deliveryState`, `response.httpStatusCode`, `errorMessage`, `sentDate`, `redelivery`, `event.eventType`, `event.ping`, and the payload's `data.type` (which settles the ping-type unknown, §16).

`024-quickr/maintenance/register_asc_webhook.yml` (on the quickR host; dry run unless `quickr_asc_webhook_apply=true`):

1. `docker compose exec -T backend python scripts/asc_webhook.py ensure --url https://quickr.bahumia.com/api/v1/webhooks/app-store-connect` (plus `--rotate-secret` when `quickr_asc_webhook_rotate_secret=true`);
2. `ping`, keeping `sent_after`;
3. poll `docker compose logs --since <sent_after> backend` for up to 60 s for a `feedback.webhook_ping` or `feedback.webhook_ignored` line (either proves the HMAC verified), parse `cf_connecting_ip=`, and assert it is in `quickr_asc_webhook_expected_ranges` (default `["17.0.0.0/8"]`, `ansible.utils.ipaddr`). In the §13.5 fallback the play runs with `quickr_asc_webhook_expected_ranges=[]`, which skips the assertion and prints the address instead;
4. `deliveries --since <sent_after>`: assert the ping's delivery (`event.ping` true) is `SUCCEEDED` with 200, and print its payload type.

If step 3 finds `feedback.signature_rejected` instead, the play fails with "secret out of step: re-run with quickr_asc_webhook_rotate_secret=true". Running the play again is idempotent (`unchanged`, one more ping).

**Rotating the secret:** `make secrets-roll NAME=service/quickr/asc-webhook-secret`, deploy (`024-quickr/main.yml TAGS=deploy`, which restarts the backend with it), then this play with `quickr_asc_webhook_rotate_secret=true`. Deliveries between the deploy and the PATCH fail the HMAC (401); reconcile picks those items up.

### 13.5 If Apple isn't in 17/8

When no ping line arrives and the delivery shows a 403 from Access: Apple's address is outside 17/8 (Access logged nothing we can read with the current token scope). With the owner's go:

1. apply §13.2 with the `everyone` fallback;
2. run §13.4 with `quickr_asc_webhook_expected_ranges=[]` and note the printed `cf_connecting_ip`;
3. if it belongs to a published, stable Apple range, narrow the include to that range (a new var `cf_asc_webhook_ranges`), re-verify, and run §13.4 with `quickr_asc_webhook_expected_ranges` set to it; otherwise stay on Everyone + HMAC + reconcile, and record that decision in `docs/hosting/testflight-feedback.md`.

Either way, a missed delivery costs only latency: reconcile picks the item up within 10 minutes.

In all cases the IP is evidence for the Access rule only; it authorises nothing in the app (§5.1).

## 14. Tests and acceptance

### 14.1 Backend [be]

- **Fixtures:** `backend/tests/fixtures/asc/`. The list fixtures are **derived from the real responses** saved at `/private/tmp/claude-501/-Users-richie-code-quickr/33a89465-f367-4301-88f7-7cffae5845b0/scratchpad/asc-probe/` (`betaFeedbackScreenshotSubmissions.json`, `betaFeedbackCrashSubmissions.json`, and the JPEG), sanitised: **both** emails (the submission's `attributes.email` and the included `betaTesters` `email`), the testers' `firstName`/`lastName`, and the `appDevices` details replaced with fixed fakes, the comment text replaced, image URL query strings replaced with `?sig=test`. Keep the real shapes as they are (the null build relationship, the null attributes, the `included` testers' extra attributes). The rest are shaped exactly like Apple's documented responses (DocC examples and attribute lists): `screenshot_submission.json` (two screenshots, included build and tester), `crash_submission.json`, `crash_log.json`, `list_screenshots.page1.json` (with `links.next`) and `.page2.json`, `list_crash.json`, `pre_release_version.json`, `webhook_screenshot_created.json`, `webhook_crash_created.json`, `webhook_ping.json`, `error_429.json`. A `README.md` there says which are derived from real responses and which are synthesised from the docs. The remaining real recordings come later, in FB-FIXTURES (§15): GET-by-id, a crash log and the webhook payloads, redacted the same way as the derived list fixtures (both emails, tester names and `appDevices` replaced; image URLs' query strings removed), as `*.recorded.json`, with the mapping tests run over both sets. Test images are generated in the test (a 2×2 PNG and JPEG via raw bytes; no Pillow dependency).
- **Fake ASC:** `backend/tests/fake_asc.py`, an `httpx.MockTransport` app like `fake_apns.py`: serves the fixtures by path, serves images from a fake CDN host, records requests, and **verifies each JWT** (decodes with the public key: `alg` ES256, `kid`, `iss`, `aud == "appstoreconnect-v1"`, `exp − iat ≤ 1200`), and asserts no `Authorization` header reaches the CDN host. Knobs: expire an image once, 429, 401 once, 404, an oversize image, an HTML body as an "image".
- `test_feedback_webhook.py`: Apple's HMAC vector; valid, missing, malformed, mismatched (one byte of body changed), uppercase hex accepted; 503 when disabled (and when only the secret is missing); 413; 400 cases; ping → 200 `pong`, nothing stored, log line has `cf_connecting_ip`; unknown type → `ignored`; created → 200 then the row exists (`BackgroundTasks` run in the ASGI test client); the same delivery twice → one row, second answer `duplicate`; a replay for a missing `asc_id` within 60 s schedules no second ingest; an outdated `X-QuickR-Client` header is not 426; the route is absent from `app.openapi()`.
- `test_feedback_ingest.py`: every mapping row of §4.2 (screenshot and crash); `source_data`, with the screenshot URLs' query strings gone, and its size cap; the destination checks (an `http://` URL, port 8443, userinfo, `evil-apple.com`, `apple.com.evil.net`, and a redirect from an allowed host to a non-Apple host: all `download_failed` with `blocked_destination`, no request made to the blocked URL; `tf-feedback.itunes.apple.com` and a redirect between `*.apple.com` hosts are allowed; more than 3 redirects → `download_failed`). The fake CDN in `fake_asc.py` therefore serves images from an `*.apple.com` host; `links.next` to another host is not followed; a stored screenshot's bytes are never replaced by a retry; the GET-by-id 400 fallback (flag set, reconcile requested); the expired-URL refetch; `too_large`, `unsupported_type` (HTML bytes); crash log 404 → complete without a log; crash log 500 → partial, retried to complete; 10 failures → failed; `AscGone`; concurrent ingest of one `asc_id` → one row; ingest never touches status, note or issue URL.
- `test_feedback_reconcile.py`: empty table → backfills every page; stops on a known item older than 48 h but not on one inside the window; the daily full sweep finds a missing item behind a known old one, and records `feedback.last_full_sweep_at` only when it completes; retries partial rows, each at most once per run; uses lock `0x716B7203` and never `FEED_LOCK_ID`; 429 stops the run; a held advisory lock skips the run; not started when unconfigured.
- `test_api_feedback.py`: default list returns basics with every group `null`; each group alone; `all` (no `source_data`); `source_data`; unknown include → 422; filters (`status` repeated, `source`, `kind`, `build`, `since`); cursor: two pages, a row inserted at the head between them neither repeats nor is skipped, a bad cursor → 422; get 404; PATCH absent/null/empty semantics, invalid status, `ftp://` URL → 422, `{}` no-op, the F10 precondition (409 `server_mismatch`); screenshot headers (type, length, cache-control, ETag, nosniff), 304 on `If-None-Match`, 404 when unavailable; list queries never select `data` (assert with a SQLAlchemy `before_cursor_execute` listener).
- `test_mcp.py` additions: the three tools listed with typed output schemas; `include` behaviour; image blocks only with `screenshots`; HEIC → text note; limit > 10 with screenshots → ToolError; `clear_note`/`clear_issue_url`; INSTRUCTIONS mentions `list_feedback`.
- `test_feedback_monitoring.py`: missed accounting (§6.3): no webhook active → backfill of 3 items gives `missed=0`, streak 0; a ping **before** the first full sweep completes, then the sweep finds an item submitted after the ping → still `missed=0` (backfill boundary); after the boundary, an unannounced item older than the grace → `missed=1`, streak 1, then 2; a run that stores a miss and then fails → streak 0, and the next completed run counts the miss; a failed run between two missing runs resets the streak; an announced item whose ingest failed → not missed; an unannounced item inside the grace → deferred, not ingested, not missed; an item submitted before `webhook_active_since` found by a full sweep → not missed; an empty run resets the streak; a failed run leaves it; the `feedback.reconcile_found` line's fields. The metrics file: exact text (HELP/TYPE lines, values) after a run, atomic replace (no temp file left), counters move on fetch failures, signature rejections and auth failures and keep their values across an app restart (they are in `app_settings`), the heartbeat timestamp moves, nothing written without `QUICKR_FEEDBACK_METRICS_DIR`, a write error logs `feedback.metrics_write_failed` and doesn't fail the run.
- `test_config` (or within the above): partial configuration logs `feedback.config_incomplete` and disables; a bad PEM logs `feedback.config_invalid`.
- Existing suites stay green: `test_migrations`, `test_openapi`, `test_api_fixtures` (new records), `test_request_goldens` (with `NO_GOLDEN_YET`).

### 14.2 PWA [pwa]

Vitest with the existing fake server (`src/test/fakeQuickrServer.ts`, extended with the feedback routes): the list renders basics and thumbnails and requests `include=build&include=device&include=screenshots`; status and kind filters change the query; "Load more" sends `cursor`; the detail renders each section, the crash log collapsed; Save sends a PATCH with only the changed fields and refreshes; the service worker's `NO_CACHE` and `SKIP_OPERATIONS` contain the feedback paths and operations. `make check-frontend` green.

### 14.3 iOS [ios]

§12.4, run with `swift test --filter` on the host first; a compile check of the app (`build-for-testing`, no simulator). No UI test in v1 (the screens are online-only and need a server with feedback rows); if a UI test is added later it uses the integration stack.

### 14.4 IaaC [iaac]

`ansible-lint` and the repo's `make test` for the changed plays; the role's molecule scenario (if it has one) with ASC enabled and disabled, and the metrics directory, mount and link; the promtool cases of §8.3 (`maintenance/test_alerts.yml`), green; dry runs of §13.2 and §13.4 printing the plan; then applied, and `verify_quickr_published.yml` passing all legs.

### 14.5 End-to-end acceptance (owner and team-lead, after deploy)

Pre-conditions: `feat/feedback` merged to `main`, released and deployed (server first, per the client-versions skill; it's additive, so old clients keep working), §13.1–§13.4 applied.

| id | step | pass when |
| --- | --- | --- |
| E1 | backend starts with ASC configured | no `feedback.config_*` line; within ~1 min `feedback.reconcile_found found=2 missed=0 webhook_expected=false` (the backfill: the existing screenshot and crash submissions) |
| E2 | `register_asc_webhook.yml` applied | webhook `created`, ping logged with `cf_connecting_ip` in 17/8 (or §13.5 followed and recorded) |
| E3 | the owner sends TestFlight feedback from an iPhone: a screenshot, a comment of two lines | within a minute: `feedback.webhook_received` then `feedback.ingested state=complete source=webhook` |
| E4 | PWA ▸ Settings ▸ Feedback | the item is first, with its thumbnail, the comment's first line, status New; the detail shows the full screenshot |
| E5 | iOS ▸ Settings ▸ Feedback | the same item; the screenshot loads; setting the status to Triaged succeeds, and the PWA shows Triaged after a refresh |
| E6 | MCP: `list_feedback`, then `get_feedback(id, include=["all"])` | the agent sees the image content and the comment; `issue_url` is null |
| E7 | the Apple delivery log (`asc_webhook.py deliveries`) | the E3 delivery `SUCCEEDED` with 200 |
| E8 | redeliver the E3 event from App Store Connect | 200 `duplicate`, still one row |
| E9 | the crash submission of 2026-10-21 (`AJkNqaay7hv3BBsG5EzEV_g`), imported by the E1 backfill | a `crash` item whose detail shows the crash log (within Apple's 120 days) |
| E10 | Prometheus after E2 | `quickr_feedback_webhook_expected == 1`, `quickr_feedback_reconcile_missed_consecutive_runs == 0`, and no feedback alert firing (the E1 backfill did not alert) |

## 15. Plan

Branch `feat/feedback` (off `main` c3fd1049). WP branches `feedback/<wp>` off `origin/feat/feedback`, one PR each into `feat/feedback`. Order: **FB-BE first** (it publishes `openapi.json`, the generated TS client and the API fixtures); **FB-PWA and FB-IOS in parallel after FB-BE is merged**; **FB-IAAC in parallel from the start**, except its registration step, which needs the deployed backend.

Between the FB-BE and FB-IOS merges, `feat/feedback`'s iOS contract tests (`endpointTableMatchesOpenAPI`, `responseDecodesAndMaps`) fail, because `openapi.json` and the fixtures have operations the iOS table lacks. That is expected on the integration branch (feat branches have no required checks). `make check` covers the backend and the frontend only (`check-ios` is separate), so FB-BE's "`make check` green" holds; `make check-ios` is red from the FB-BE merge until FB-IOS merges, and `feat/feedback` MUST NOT merge to `main` before then.

### FB-BE · backend · be · L

- **Scope:** §2–§10: models and migration (four tables); the missed-delivery accounting and the metrics file (§6.3, §8.2); `services/feedback/` (`asc.py`, `ingest.py`, `reconcile.py`, `queries.py`); `api/webhooks.py`; routes; `schemas/feedback.py`; errors; config; MCP tools and INSTRUCTIONS; `scripts/asc_webhook.py`; the contract artefacts of §9.7; the docs: `docs/hosting/testflight-feedback.md` (new: what it does, the env vars, the key, registration, rotation, the 17/8 note, troubleshooting by log event) and a short section in `docs/hosting/cloudflare-access.md` beside the AASA one.
- **Areas:** `backend/` (app, alembic, scripts, tests), `openapi.json`, `frontend/src/client` (regenerated only), `shared/fixtures/api`, `docs/hosting/`.
- **Depends on:** this spec.
- **Acceptance:** §14.1 green; `make check` (backend + frontend) green. `make check-ios` is not expected to pass (§15 above).

### FB-PWA · PWA · pwa · M

- **Scope:** §11.
- **Areas:** `frontend/src/pages/feedback/`, `router.tsx`, `pages/AppSettingsPage.tsx`, `sw.ts`, `api/persist.ts`, `src/test/`.
- **Depends on:** FB-BE merged.
- **Acceptance:** §14.2; `make check` green; screenshots of list and detail (light and dark) from a headless Playwright script against a local stack seeded through the fake ASC (a dev-only seed in the test helpers, not a new endpoint).

### FB-IOS · iOS · ios · M

- **Scope:** §12, including the golden and the `test_request_goldens.py` change.
- **Areas:** `ios/QuickrKit/Sources/QuickrData` (Contracts, API, Session), `QuickrCore/Models`, `ios/App/Settings/Feedback/`, `SettingsView.swift`, `shared/fixtures/requests`, `backend/tests/test_request_goldens.py`.
- **Depends on:** FB-BE merged.
- **Acceptance:** §14.3; `make check` green and `make check-ios`'s host tests green again (the contract tests included).

### FB-IAAC · IaaC · iaac · M

- **Scope:** §8.3 alert rules and their promtool tests, §13.1–§13.4 (plays, role incl. the metrics mount and link, verify legs, registration play), §13.5 documented in the plays' headers. The Loki rules for feedback are not needed: every feedback alert is a Prometheus rule on §8.2's metrics.
- **Areas:** IaaC `007-cloudflare/`, `024-quickr/` (main, maintenance, tests), `inventories/host_vars/quickr.yml`; `ansible-collection-services` `roles/service_quickr`.
- **Depends on:** nothing for the Access app, secrets, role and alerts (the metric names and semantics are fixed by §8.2); FB-BE deployed for the registration play, the textfile check, and E1–E10.
- **Acceptance:** §14.4; the plays' dry runs reviewed by the owner before any apply (applying touches the real Cloudflare account and server: owner's go only).

### FB-E2E · team-lead and owner · S

§14.5, after release.

### FB-FIXTURES · recorded ASC fixtures · be · S

- **Scope:** record real responses with `scripts/asc_webhook.py`'s client (a `record` subcommand added here: GET-by-id for one screenshot and one crash submission, one list page of each, one crash log, printing redacted JSON), add them as `*.recorded.json`, and run the §14.1 mapping and ingest tests over them; fix any mapping they expose (for example the GET-by-id `include` fallback of §3.2, which only reality can settle).
- **Branch:** `feedback/recorded-fixtures` off `main` after the release, PR into `main`.
- **Depends on:** FB-E2E (it needs the production key and real submissions).
- **Acceptance:** backend `make check` green with both fixture sets.

## 16. Unknowns, and how the code behaves meanwhile

| unknown | behaviour required now |
| --- | --- |
| Apple's webhook timeout, retries, ordering | answer within milliseconds (ingest in the background); any order is fine (dedupe by `asc_id`); reconcile covers missed ones |
| Apple's source IPs (unpublished) | **Settled 2026-12-04:** not only 17/8. Deliveries came from `57.102.0.0/15` and `2a01:b747::/32` (both Apple, AS714), so the path app includes all three, proven by the ping (§13.4). A new range shows as a 403 at Apple plus `QuickrFeedbackWebhookMissed`; §13.5 still applies |
| the ping payload's `data.type` | **Settled 2026-12-04:** `webhookPingCreated`. A delivery's event id equals the `event_id` the backend logs, but not the id `POST /v1/webhookPings` returns |
| screenshot URL lifetime and format | observed ~5 days and JPEG; still download at ingest, refetch on expiry (§3.3), sniff the type (§4.3) |
| whether a submission always has a build | it doesn't (observed `build.data: null`): build columns stay null, not an error (§4.2) |
| whether Alloy's textfile collector follows a symlink | **Settled 2026-12-04:** it does (all `quickr_feedback_*` series scraped, `node_textfile_scrape_error 0`) |
| image size | 10 MiB cap per image (`too_large` beyond it) |
| whether internal testers' feedback comes through | **Settled 2026-12-04:** it does (E3, the owner's internal account) |
| GET-by-id query parameters | send `include`/`fields`; on a 400, stop fetching new submissions by id and request a reconcile run instead (§3.2); FB-FIXTURES settles it with real recordings, so until then production mapping rests on the documented shapes |
| crash logs past 120 days | fetched at ingest; a 404 later stores the row without a log (§4.1) |
| a deleted tester deletes their feedback at Apple | our copy stays (no delete sync); a retry of a vanished `partial` row ends `failed` |

## 17. Changes from the #377 design

- **No crash-log endpoint and no `get_feedback_crash_log` tool:** `include=crash_log` on get (REST and MCP) returns it, so one mechanism covers it and the iOS table needs no second non-JSON body type.
- **Items carry no `screenshot_count` or URLs by default:** the owner's opt-in decision puts them in the `screenshots` group; the list screens request it.
- **`app_version`** comes from the build's pre-release version (one cached call per build), since the submission only carries the build number.
- **Reconcile every 10 minutes** (the research comment's figure), with a 48-hour overlap and partial-row retries, instead of "stop at the first stored id", which would never retry an older failure.
- **Ingest states** (`complete`, `partial`, `failed`) so a row with a failed image is visible at once and completed later.
- **Monitoring (owner requirement, 2026-12-03):** a `feedback_webhook_events` table, missed-delivery accounting with a persisted streak, a textfile metrics file, and Prometheus alerts with promtool tests (§2.4, §6.3, §8.2, §8.3) replace the Loki-only alerts.
- **Key:** the existing Admin Team key, not a new App Manager key (§13.1).
- **The webhook route is not in `openapi.json`,** so no client, golden or endpoint table has to know about it.

## 18. Adding a source

A source is a way feedback reaches trackR (TestFlight today; later perhaps in-app feedback or Play Store reviews). It shares the tables, the read API (REST, MCP), the triage and the apps; it brings only its own intake. Adding one means:

1. **A name:** a new `FeedbackSourceName` value (models and schemas). The `source` column is text, so no migration; `openapi.json` and the clients regenerate. A new `kind` value (`text`, `review`, …), if it needs one, is an enum migration.
2. **Its own intake:** under `backend/app/services/feedback/sources/<name>/`, its own ingest endpoint (a route, like TestFlight's webhook, outside `openapi.json` if it isn't a client API) or job (like reconcile), with its own configuration and lock ids. Nothing shared changes.
3. **A mapping** into the common columns (comment, reporter, build, device, screenshots, crash log where they apply; null where not) plus a `source_data` document. Document its keys and its bulky keys in this spec, as §4.2 does for TestFlight, and store it through `cap_source_data` (§2.5). Dedupe on `(source, source_id)`.
4. **Its own monitoring** if it has push delivery: missed-delivery accounting like §6.3, metrics labelled `source="<name>"`, and alerts. The REST and MCP read side needs nothing.
