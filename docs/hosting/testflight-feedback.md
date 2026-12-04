# TestFlight feedback

trackR imports TestFlight feedback (testers' screenshots with a comment, and
crash reports) from App Store Connect into its own Postgres, and shows it in the
PWA (Settings ▸ Feedback), the iOS app (Settings ▸ Feedback) and MCP
(`list_feedback`, `get_feedback`, `update_feedback`). The design is
[docs/specs/feedback.md](../specs/feedback.md).

## How it works

- **Webhook.** App Store Connect posts "submission created" events to
  `POST /api/v1/webhooks/app-store-connect`. The backend checks the HMAC
  signature, answers 200 at once, and fetches the submission from the App Store
  Connect API in the background: its fields, build and tester, the crash log,
  the build's marketing version, and the screenshots (downloaded once, stored in
  Postgres, never fetched again).
- **Reconcile.** Every 10 minutes (first 30 s after startup) the backend lists
  the app's submissions newest first and imports whatever is missing, and
  retries items whose crash log, version or screenshots failed (`partial`). The
  first run after startup, and then one run a day, walks the whole history. The
  first of those is the backfill: everything already at Apple comes in.
- **Missed deliveries.** Once the webhook has delivered (a ping counts) and the
  backfill has completed, an item that reconcile finds but the webhook never
  announced is a missed delivery: logged, counted, and alerted on.
- **Triage.** Status (new, triaged, done, won't fix), a note, and an issue URL,
  which only a person (or an agent the person asked) ever sets.

Nothing is deleted at Apple, and nothing here is deleted when Apple drops it
(crash logs after 120 days, a deleted tester's feedback).

## Configuration

| Variable                                        | Meaning                                                                       |
| ----------------------------------------------- | ----------------------------------------------------------------------------- |
| `QUICKR_ASC_KEY_ID`                             | The App Store Connect API key's id                                            |
| `QUICKR_ASC_ISSUER_ID`                          | The key's issuer id                                                           |
| `QUICKR_ASC_KEY_P8` or `QUICKR_ASC_KEY_P8_FILE` | The `.p8` key: PEM text (literal `\n` allowed), or a path to it               |
| `QUICKR_ASC_APP_ID`                             | Apple's numeric app id (trackR: `6825448752`)                                 |
| `QUICKR_ASC_WEBHOOK_SECRET`                     | The webhook's shared HMAC secret                                              |
| `QUICKR_FEEDBACK_RECONCILE_INTERVAL_SECONDS`    | Reconcile interval, default 600                                               |
| `QUICKR_FEEDBACK_METRICS_DIR`                   | Where to write `quickr_feedback.prom` for the textfile collector; unset: none |

- **Ingest** (reconcile) runs when the key id, issuer id, key and app id are all
  set, and the scheduler is enabled (`QUICKR_SCHEDULER_ENABLED`). The **webhook**
  also needs the secret; without it, it answers 503 `feedback_disabled`.
- Nothing set: feedback is off, silently (dev, tests, CI). Partly set:
  `feedback.config_incomplete` at startup, naming what's missing, and off. A key
  that can't be read or isn't a P-256 key: `feedback.config_invalid`, and off.
- Reading feedback (REST, MCP, the apps) never needs any of this.

**The key.** The Team key in 1Password `service/quickr/asc-api-key` (fields
`credential`, `key_id`, `issuer_id`; role Admin, which can read feedback and
create webhooks). Production mounts it at `/run/secrets/quickr/asc.p8`. The
webhook secret is `service/quickr/asc-webhook-secret`.

## Registering the webhook

`backend/scripts/asc_webhook.py` (in the image) uses the same settings and
prints one JSON object per command, never the secret:

```bash
docker compose exec -T backend python scripts/asc_webhook.py status
docker compose exec -T backend python scripts/asc_webhook.py ensure \
  --url https://quickr.bahumia.com/api/v1/webhooks/app-store-connect
docker compose exec -T backend python scripts/asc_webhook.py ping --url <url>
docker compose exec -T backend python scripts/asc_webhook.py deliveries --url <url> --since <time>
```

`ensure` creates the webhook (both feedback event types, enabled), or fixes
`enabled`/event types, or says `unchanged`. Apple never shows the secret back,
so a mismatch only shows on a delivery: the ping logs
`feedback.signature_rejected` instead of `feedback.webhook_ping`. The
`024-quickr/maintenance/register_asc_webhook.yml` play runs ensure, ping, the
log check and the delivery check.

**Rotating the secret:** roll `service/quickr/asc-webhook-secret`, deploy (the
backend restarts with it), then `ensure --rotate-secret`. Deliveries in between
fail the HMAC (401); reconcile picks those items up.

## Access: only Apple's networks

The webhook path has its own Cloudflare Access application whose Bypass
includes only Apple's own networks (AS714): `17.0.0.0/8`, `57.102.0.0/15` and
`2a01:b747::/32`
([cloudflare-access.md](cloudflare-access.md#8-the-app-store-connect-webhook-testflight-feedback)).
Apple publishes no source range for these webhooks. The /8 alone was the first
guess, and it was wrong: on 2026-12-04 Apple delivered from `57.103.84.79`,
`57.103.66.181` (RIPE `NET_57_102`, Apple Inc.), `2a01:b747:3003:200::6f`,
`2a01:b747:3003:206::1f` and `2a01:b747:3006:202::21` (RIPE `APPLE-EXT`, Apple
Distribution International). Those were found in Cloudflare zone analytics
(`httpRequestsAdaptiveGroups` filtered by path), because Access logs don't
record anonymous refusals (IaaC#698).

The ping's log line carries `cf_connecting_ip`, which is how the registration
play confirms Apple's address is inside the ranges. The address is evidence for
the Access rule only; the app trusts only the HMAC. If Apple delivers from
somewhere new, the deliveries show 403 from Access and nothing reaches the
backend. Reconcile still imports everything within 10 minutes, and
`QuickrFeedbackWebhookMissed` fires. Find the address in zone analytics, check
its RIPE or ARIN owner, and add the range in both places (IaaC
`cf_asc_webhook_ranges` and `quickr_asc_webhook_expected_ranges`).

## Troubleshooting by log event

Every feedback log line starts with its event name, then `key=value` pairs.

| Event                           | Meaning and what to do                                                                                                                   |
| ------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `feedback.config_incomplete`    | Some ASC variables are set, not all: feedback is off. Set the missing ones (named in `missing=`).                                        |
| `feedback.config_invalid`       | The key can't be read or isn't a P-256 `.p8`: feedback is off.                                                                           |
| `feedback.webhook_received`     | A submission event arrived; its ingest runs in the background.                                                                           |
| `feedback.webhook_ping`         | A ping arrived and its signature verified. `cf_connecting_ip` is Apple's address.                                                        |
| `feedback.webhook_ignored`      | A signed event of another type: answered 200, nothing done.                                                                              |
| `feedback.signature_rejected`   | A delivery whose HMAC didn't verify (`reason`: missing, malformed, mismatch). Repeated mismatches: the secret is out of step; rotate it. |
| `feedback.ingested`             | An item stored (`source`: webhook or reconcile).                                                                                         |
| `feedback.ingest_partial`       | Stored, but its crash log, version or a screenshot failed (`error`); reconcile retries it, up to 10 attempts, then `failed`.             |
| `feedback.fetch_failed`         | An App Store Connect call or a download failed (`stage`, `http_status`, `error`). `error=include_rejected`: see below.                   |
| `feedback.auth_failed`          | Apple refused the key (401 twice, or 403): check the key, its role, and that it isn't revoked.                                           |
| `feedback.rate_limited`         | Apple's hourly limit hit; the run stopped and the next one continues.                                                                    |
| `feedback.reconcile_found`      | Per run: `found` new items, `missed` deliveries, the `streak`. A warning when `missed > 0`.                                              |
| `feedback.reconcile_finished`   | Per run: counts and `success`.                                                                                                           |
| `feedback.reconcile_failed`     | A run crashed (traceback follows); the loop continues.                                                                                   |
| `feedback.reconcile_capped`     | A full sweep stopped at 400 pages; older history isn't imported.                                                                         |
| `feedback.unexpected_field`     | An Apple attribute had an unexpected type (stored as null; `source_data` keeps it).                                                              |
| `feedback.metrics_write_failed` | `quickr_feedback.prom` couldn't be written (directory, permissions); retried at the next trigger.                                        |

`include_rejected`: Apple refused `include`/`fields` on a GET by id. The backend
then stops fetching new submissions by id and lets reconcile (whose list
requests document `include`) import them; partial retries fetch by id without
`include`. A read-only check on 2026-12-03 found Apple accepting it.

## Metrics and alerts

With `QUICKR_FEEDBACK_METRICS_DIR` set, the backend writes
`quickr_feedback.prom` (written atomically: at startup, after every reconcile
run, after a counter changes, and every 5 minutes). Every value comes from
Postgres: the counters (`missed_items_total`, `fetch_failures_total`,
`signature_rejections_total`, `auth_failures_total`) live in `app_settings` and
survive restarts. The Prometheus alerts on them are in the IaaC repo
(`QuickrFeedbackWebhookMissed`, `…MissedRepeatedly`, `…FetchFailing`,
`…SignatureRejected`, `…AuthFailing`, `…ReconcileFailing`, `…ReconcileStale`,
`…MetricsStale`, `…NotConfigured`, `…MetricsMissing`); see the spec, §8.
