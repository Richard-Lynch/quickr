---
name: client-versions
description: How quickR's API levels and forced updates work, and the procedures that touch them. Use when making a breaking API or wire change (bumping shared/api-level.json), merging main into an integration branch at a different API level, resolving compat/supported-clients.json conflicts, handling TestFlight bot PRs, tagging a release, or deciding the deploy order for app and server.
---

# Client versions: API levels, the compat gate and releases

The spec is `docs/specs/client-versions.md`, and the gate is `docs/ios/specs/compatibility.md`. This skill is the
operational checklist. When they disagree, the specs win; fix this file.

## The mechanism in one screen

- **The source of truth is `shared/api-level.json`:** `{"api_level": N, "min_client_level": {"ios": M, "web": M}}`.
  `make api-level` writes the generated copies, and CI fails if any is stale:
  - `backend/app/api_level.json`
  - `frontend/src/api/apiLevel.json`
  - `ios/QuickrKit/Sources/QuickrCore/APILevel.swift`
- **Clients send** `X-QuickR-Client` with their build level.
- **The server answers** with `X-QuickR-Api-Level` and `X-QuickR-Min-Client-Level`.
  - **Below the minimum:** a middleware returns `426 client_outdated` **before the route runs**. iOS holds its outbox and
    shows "Update required"; the PWA reloads.
  - **Above the server's level:** a warning only (the "server is older" note).
  - **Not checked:** requests with no client headers (curl, scripts, tests), MCP (it's in-process), `/health` and
    `getClientVersions`.
- **Emergency lever:** `QUICKR_MIN_CLIENT_LEVEL_IOS` / `_WEB` in the backend environment can only **raise** the
  minimum, clamped to `api_level`.
- **`compat/supported-clients.json`** lists the TestFlight builds, each with an `api_level`.
  `compat/client_fixtures.py` checks only the builds with `min_client_level.ios <= level <= api_level` at the checkout,
  and prints the ones it skips. So a listed build outside that range is harmless.
- **The CI jobs** (`compat.yml`):
  - **`openapi breaking`:** compares against the supported clients and the newest `v*` tag in HEAD's history.
  - **`old requests`** and **`old clients`:** listed builds' requests, and their decoding suites, against this server.
  - **`api level`:** `min <= level`; neither may go down compared with the base; the copies are fresh.
  - **`compat gate`:** the required aggregate.

## Is it a breaking change? Then bump

It's breaking when a client at the current `api_level` would mis-handle the new server. Examples:
- a removed or renamed field or operation, or a narrower type;
- a new event, item kind or enum value that an old fold or decoder would misread;
- new semantics for an existing field.

Additive optional fields that old decoders ignore are **not** breaking.

1. In the same PR, set `api_level += 1` and `min_client_level.ios = min_client_level.web = api_level`.
2. Run `make api-level`, then `make client vectors`, then `make check`.
3. Builds now below the minimum MAY be removed from `supported-clients.json` in that PR. They're skipped either way.
4. Don't use `openapi-break-approvals.txt` for a change that breaks a client. It's only for breaks no client can
   observe.

## Merging main into an integration branch at another level (e.g. `feat/t2` at 2, main at 1)

1. Make a sync branch off the integration branch, then `git merge origin/main`.
2. **`shared/api-level.json` and its generated copies:** keep the **integration branch's** (higher) values. Never lower
   them. Re-run `make api-level` after resolving.
3. **`compat/supported-clients.json`:** take the **union** of both lists, keyed by `build`. `client_fixtures.py` skips
   entries outside `[min, api_level]`, so main's lower-level builds are skipped on the integration branch, and the
   integration branch's higher-level builds are skipped on main.
   - **Exception:** don't list a **pre-release build nobody runs** (an rc built mid-programme). It would be held to the
     branch's later additive fields.
4. Run `make client vectors`. Restore known generated drift, such as tzdata in `due-vectors.json`, rather than
   committing it.
5. Run `make check`.
6. Grep for conflict markers before committing.
7. **Land it so ancestry is kept.** The repo is squash-only. Once the sync PR is green, fast-forward the integration
   branch to it: `git push origin origin/<sync>:refs/heads/<integration>`. Don't squash it, or the next sync re-conflicts.

## Tags, TestFlight and the bot PR

- **A `v*` tag** publishes both images (`release.yml`) and uploads a TestFlight build (`testflight.yml`).
- **Tag only releases cut from main.** The newest `v*` tag in HEAD's history is the OpenAPI baseline (#284). An rc
  tagged `v*` on an integration branch broke main's baseline: see #285, and use a non-`v*` name for rc builds until it's
  fixed.
- **TestFlight's `record` job** opens `compat/testflight-<build>`. That bot PR adds the uploaded build, its sha and its
  level to `supported-clients.json`, so later PRs keep the server compatible with it. A PR opened by `GITHUB_TOKEN`
  starts no workflows, so until that's fixed, push an empty commit to the branch over HTTPS, wait for green, then
  squash-merge.

## Deploy order (server lives in the IaaC repo, `inventories/host_vars/quickr.yml`)

- **A patch (no migration, no level change):** order doesn't matter.
  1. Set `quickr_build` to the full release sha, and set **both** image digests from GHCR.
  2. Take a pre-deploy dump (`systemctl start quickr-pgdump` on the guest).
  3. Run `make play PLAYBOOK=playbooks/01-homelab/03-application-services/024-quickr/main.yml TAGS=deploy`, then
     `verify_quickr_published.yml`.
  4. If `make play` refuses, run `make deps-install` first.
- **A level bump:** **the app first.** Tag, wait for TestFlight, have the user **install it**, and only then deploy the
  server. Deploying first would lock out the installed build until its replacement exists.
- **Migrations:** the backend entrypoint applies them (`alembic upgrade head`). Always take the dump first.

## Pitfalls

- **Draft PRs:** the `ios gate` and `compat gate` refuse to certify a draft. A **re-run replays the draft event** and
  fails again. Push a commit, or close and reopen the PR, to get a fresh event.
- **Stale branch:** `gh pr merge` can fail with "N of N required status checks are expected" just after
  `update-branch`. Wait for the new checks, or use `--auto`.
