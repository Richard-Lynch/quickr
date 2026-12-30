---
name: app-store-connect
description: Where trackR's App Store Connect API key lives (1Password and local) and how to call the App Store Connect API with it — TestFlight builds, TestFlight feedback (screenshots, crash reports), webhooks, app metadata. Use whenever a task needs the ASC API, the issuer ID or key ID, the .p8, or asks to read TestFlight feedback outside the app.
---

# App Store Connect API key and how to use it

## Where the key is

| What | Value |
| --- | --- |
| Key | Team key **"quickR TestFlight"**, Key ID `269M6QBDLK`, access **Admin** |
| Issuer ID | `d667922c-512c-42aa-92ff-ea48737b9153` (App Store Connect ▸ Users and Access ▸ Integrations ▸ App Store Connect API) |
| App | "trackR App", ASC app id `6825448752`, bundle id `com.bahumia.quickr` |
| **Copy of record** | 1Password, vault **`Ansible-Homelab-Secrets`**, item **`service/quickr/asc-api-key`** (id `mny6wooli3iwi5daaa3ws56gju`). Fields: `credential` (the .p8), `key_id`, `issuer_id`, `role`, `purpose`, `last_rotation`. Apple allows one download of a .p8, so this item is the backup. |
| Local copy | `~/.config/quickr/asc.env` (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH`), with the .p8 at `~/.config/quickr/AuthKey_269M6QBDLK.p8`. Both are mode 600. |
| CI | GitHub environment `testflight` secrets `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (used by `.github/workflows/testflight.yml`; it only deploys from `v*` tags). |

The key isn't the APNs push key. That one is `service/quickr/apns-auth-key`, Key ID `648F64NPQ9`, and it has no issuer ID.

### Reading it from 1Password

The IaaC service account can read the vault:

```bash
cd /Users/richie/code/IaaC && set -a && source .headless.env && set +a
op read "op://Ansible-Homelab-Secrets/mny6wooli3iwi5daaa3ws56gju/issuer_id"
op read "op://Ansible-Homelab-Secrets/mny6wooli3iwi5daaa3ws56gju/credential" > "$tmp/AuthKey.p8"
```

Use the item id, not the title, in `op://` references: the title has slashes in it.

- Never print the .p8, and never commit it.
- The issuer ID and key ID are identifiers, not secrets.
- If `~/.config/quickr/asc.env` is missing, rebuild it from the 1Password item.

## Calling the API

The token is an ES256 JWT:

- header: `kid` = key id, `typ` = `JWT`;
- claims: `iss` = issuer id, `iat` = now, `exp` = at most now + 20 min, `aud` = `appstoreconnect-v1`.

Send it as `Authorization: Bearer <jwt>` to `https://api.appstoreconnect.apple.com/v1`. The rate limit is about 3,600 requests an hour per key; the `x-rate-limit` header shows what's left.

For ad-hoc scripts, run outside the project so uv doesn't re-sync `backend/.venv`:

```bash
uv run --no-project --with pyjwt --with cryptography --with httpx python -I script.py
```

Running `uv run --with …` from `backend/` re-syncs that venv and removes packages from it.

```python
import os, time, jwt, httpx
env = dict(l.strip().split("=", 1) for l in open(os.path.expanduser("~/.config/quickr/asc.env")) if "=" in l and not l.startswith("#"))
now = int(time.time())
tok = jwt.encode({"iss": env["ASC_ISSUER_ID"], "iat": now, "exp": now + 1200, "aud": "appstoreconnect-v1"},
                 open(env["ASC_KEY_PATH"]).read(), algorithm="ES256", headers={"kid": env["ASC_KEY_ID"], "typ": "JWT"})
asc = httpx.Client(base_url="https://api.appstoreconnect.apple.com/v1", headers={"Authorization": f"Bearer {tok}"})
```

## TestFlight feedback

- **List screenshot feedback:** `GET /apps/6825448752/betaFeedbackScreenshotSubmissions?sort=-createdDate&limit=50&include=build,tester`. Crash feedback uses the same call on `betaFeedbackCrashSubmissions`.
- **Crash log:** `GET /betaFeedbackCrashSubmissions/{id}/crashLog` returns it in `data.attributes.logText`. Apple keeps crash reports for 120 days.
- **Screenshots:** `attributes.screenshots[] {url, width, height, expirationDate}`. Seen on 2026-12-03:
  - JPEG, about 230 KB, 1320×2868;
  - the signed URL lasted about 6 days;
  - fetch it without an auth header.
- **No date filter.** Page newest first and stop at the last id you've seen.
- **The app ingests these itself** (quickr#377, spec `docs/specs/feedback.md`), into Postgres, readable through the REST API, MCP and the UIs. Prefer those over calling Apple directly once the feature ships.

## Webhooks

- **Manage:** `GET /apps/6825448752/webhooks`, then `POST /webhooks` to create one and `POST /webhookPings` to test it.
- **Signature:** deliveries carry `x-apple-signature: hmacsha256=<hex>`, the HMAC of the raw body with the webhook's secret.
- **Roles:** creating or managing webhooks needs Admin or App Manager; this key is Admin.

## Rotating the key

1. Create the new key in App Store Connect and download its .p8 (Apple allows one download).
2. Update the 1Password item (`credential`, `key_id`, `last_rotation`).
3. Update the GitHub `testflight` environment secrets and `~/.config/quickr/asc.env`.
4. Re-converge the backend (024-quickr), which reads `QUICKR_ASC_*` from the item.
5. Revoke the old key last.
