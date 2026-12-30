# trackR for iOS

The native SwiftUI app. Plans and decisions are in `docs/ios/` (start with
`PLAN.md`); this file covers building, testing and running.

## Requirements

- Select a stable Xcode with an iOS 27.0 or newer simulator SDK. CI and
  TestFlight use Xcode 27.1. Install xcodegen with `brew install xcodegen`.
- Simulator setup is automatic. No physical device is involved. The first
  run may download several GiB per missing runtime. `make check` stays Xcode-free.

No Apple Developer team is needed for simulator work. For device builds later,
copy `Local.xcconfig.example` to `Local.xcconfig` (gitignored) and set
`DEVELOPMENT_TEAM`.

Onboarding prefills the server address from `QUICKR_DEFAULT_SERVER_URL`
(`Config/Shared.xcconfig`): `https://quickr.bahumia.com` in Release (TestFlight)
and nothing in Debug. The field stays editable. To use another server in your own
Release builds, set `QUICKR_DEFAULT_SERVER_URL[config=Release] = https:/$()/…` in
`Local.xcconfig`. A plain setting there would also prefill Debug, where the UI
tests type their own address.

## Simulator policy

`make check-ios` tests **iPhone 16 Pro Max** at the deployment minimum
from `project.yml` and on the selected stable Xcode simulator SDK when it
supports that model. Device-specific runtimes are skipped. For example,
27.1 supports only iPhone Duo here, so both roles use the same 27.0
simulator. Each distinct destination runs Unit, UI and Intents once.
The model is set in `scripts/runtime.py`. No phone is queried.

An Xcode upgrade advances the current role automatically. A missing runtime
triggers `xcodebuild -downloadPlatform iOS -buildVersion VERSION`. If the
minimum cannot run that model, the check fails. QuickR creates one simulator
per worktree and compatible version, with no shared base required. Explicit
names and UDIDs bypass provisioning. CI reuses or creates the same model at
the minimum (`IOS_SIM_CI` overrides the model).

Prefer one runtime. When the hosted image supports the current SDK, raise
`options.deploymentTarget.iOS` and `IPHONEOS_DEPLOYMENT_TARGET` in
`project.yml` plus the iOS platform in `QuickrKit/Package.swift` together
in a PR. Merge after the hosted minimum test passes. CI checks agreement
and rejects decreases against the base revision. Keep the Xcode pins in
both workflows aligned. A local Xcode upgrade alone cannot drop support
for an OS in a shipped app.

### Shared runtime cleanup

Run `make ios-runtime-audit` alongside `make ios-prune IOS_PRUNE_DRY_RUN=1`.
Export `IOS_RUNTIME_PINS` as comma- or space-separated builds, versions or
image UUIDs needed by other projects. Supply any simulator overrides to the
audit too. Unknown last use is not evidence of disuse. A spare warning is a
prompt to review all linked devices and other Xcode installations. Neither
target removes runtime images.

Only after confirming an image is expendable, copy its exact UUID from
a fresh audit and run `xcrun simctl runtime delete <UUID>` manually.
Avoid bulk deletion with `--outdated`, which can select the preferred build.
Removing an image can strand devices. Re-run `make ios-runtime-audit`,
`make ios-check-ci` and `make check-ios` to verify both selectors and plans.
If an image is listed as Ready but device creation reports
`runtime path not found` after cleanup, CoreSimulator may have cached the
removed build. Wait until all simulators are shut down and no other jobs
are using them, then run `launchctl stop com.apple.CoreSimulator.CoreSimulatorService`
and repeat the audit. The next simctl call starts the service again.
Try this before downloading another build of the same version.

For historical parity use a separate checkout at the old revision, install
the matching runtime via Xcode if available, verify its build and pin it
for as long as needed.

## Make targets

Run from the repo root. The simulator variables take a name or UDID: `ios-test`
uses `IOS_SIM_MIN` (default `@minimum`), `ios-uitest` and `ios-sim-run`
use `IOS_SIM` (default `IOS_SIM_MIN`), and `check-ios` uses `IOS_SIM_MIN` and
`IOS_SIM_CUR`. When a target's variable isn't set (and `CI` isn't), it runs on
this worktree's own simulator (`sim-clone.sh`, created on first use).

| Target                        | Does                                                                                                                                                                                          |
| ----------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `make ios-gen`                | Generate `ios/quickR.xcodeproj`, the Info.plists and entitlements from `project.yml`                                                                                                          |
| `make ios-build`              | Simulator Debug build                                                                                                                                                                         |
| `make ios-core-test`          | `swift test` for `QuickrKit` on the Mac, strict cooperative pool (fast; Core and Data; skips the real-time tests)                                                                             |
| `make ios-release-test-build` | QuickrKit and its tests compile in Release (`swift test -c release --list-tests`; `swift build --build-tests` can't: Release has no testability for the `@testable` test files)               |
| `make ios-timing-test`        | The real-time tests (`TimingTests`, `MultiProcessTests`) alone, one at a time, normal pool (`QUICKR_TIMING_TESTS=1`)                                                                          |
| `make ios-lifecycle-test`     | The GRDB-suspension lifecycle tests, alone in their own `swift test` process (`ios-core-test` skips them; `check-ios` and CI run it)                                                          |
| `make ios-test`               | Unit test plan on the minimum simulator                                                                                                                                                      |
| `make ios-uitest`             | UI test plan on `IOS_SIM`                                                                                                                                                                     |
| `make check-ios`              | The local gate: gen, swift test, Unit, UI and Intents once per distinct destination, lint, Xcode version |
| `make ios-check-ci`           | Build and run the Unit plan without signing on the exact deployment minimum |
| `make ios-runtime-audit`      | Read-only inventory of shared iOS runtime images |
| `make ios-sim-run`            | Build, install and launch; `URL=quickr://...` then opens a link                                                                                                                               |
| `make ios-shots`              | Clean status bar, light and dark screenshots into `IOS_SHOTS` (default `docs/ios/demo/m0`)                                                                                                    |
| `make ios-demo-record`        | Record a launch and convert it to `IOS_GIF`                                                                                                                                                   |
| `make ios-lint` / `ios-fmt`   | swift-format lint / format in place (config in `ios/.swift-format`). `check-ios` fails without swift-format; `ios-lint` only warns                                                            |
| `make ios-resolve`            | Update the package pins (see below)                                                                                                                                                           |
| `make ios-clean`              | Remove the generated project and all build output                                                                                                                                             |
| `make ios-device-run`         | Signed Debug build, install and launch on the paired iPhone (`IOS_DEVICE`, `URL=`); see [docs/ios/demo/DEVICE-DAY.md](../docs/ios/demo/DEVICE-DAY.md)                                         |
| `make ios-testflight`         | Archive (Release) and upload to TestFlight with the App Store Connect API key; see [TestFlight](#testflight)                                                                                  |
| `make ios-testflight-dry-run` | The same archive unsigned, then the steps an upload would take; no credentials, nothing exported                                                                                              |

Override the simulators with `IOS_SIM_MIN=... IOS_SIM_CUR=...`. Build output
goes to `ios/build/` (DerivedData in `build/dd`, package checkouts in
`build/spm`, test results in a directory of each run's own,
`build/results/<plan>-<date>-<time>-<random>/<plan>.xcresult`, whose path `test.sh` prints
first (`IOS_RESULT_BUNDLE=<new path>` picks it instead); read one with
`xcrun xcresulttool get test-results summary --path ...`).

**Hangs and simulator load.** Every `xcodebuild` and `swift test` runs under
`scripts/watchdog.sh`, in a process group of its own. It is killed, with
everything it started, after `IOS_WATCHDOG_SILENCE_MIN` minutes without any
output, even part of a line (default 20; 40 for package resolution and a first
build; exit 124), after `IOS_WATCHDOG_TEST_SILENCE_MIN` minutes without output once
the tests are running, when that is set (from a test process's first line; CI sets 5,
with 8 before it, so a hung test is not left to the step's time limit), or 60 s (`IOS_WATCHDOG_GRACE_SECS`) after xcodebuild's final
`** … SUCCEEDED/FAILED **` line if it hasn't exited (the status that line
reports). `IOS_WATCHDOG=0` turns it off. Every 60 s
(`IOS_WATCHDOG_HEARTBEAT_SECS`) it prints `ios: still running …` with the output so far
and the time since the last output, since `xcbeautify --quiet` hides most of a healthy
run. xcbeautify writes to a pseudo-terminal (`scripts/linebuffered.py`) so its lines
stream instead of arriving all at once when it exits. Test plans also run with test timeouts
(`IOS_TEST_ALLOWANCE`, default 300 s per test).

Simulators boot through one admission (`sim-clone.sh`, `test.sh`, `sim-run.sh`):
it refuses while `IOS_SIM_CAP` (default 2; 0 = off) other quickR simulators
(worktree clones and the base `quickR …` devices alike) are booted, and names them; `sim-clone.sh --wait` or `IOS_SIM_WAIT=1` waits for a
slot instead. A machine-wide lock covers the check and the boot, so two
worktrees can't both take the last slot. Waiters are served first come, first served: each
takes a ticket and only the oldest live one gets a freed slot (it prints its place in the
queue); a dead waiter's ticket is skipped. A clone that is already booted never
counts against itself. `sim-clone.sh` boots its clone; `--no-boot` only prints
the UDID. Automated runs (`test.sh` and everything built on it, `check-ios`, the perf, demo,
shots and proof scripts) hold the simulator they use and shut it down when they end, by error
or signal too, if they booted it and no other run still holds it; a simulator that was already
booted (by `sim-run.sh`, `sim-clone.sh` or Xcode) stays booted. `IOS_SIM_KEEP=1` keeps it
booted for an interactive session afterwards. A new boot also needs room: it is refused under
`IOS_SIM_MIN_FREE_GB` (default 15) free on the simulators' disk, and waits up to
`IOS_SIM_MEM_WAIT` seconds (default 600) while `memory_pressure` reports under
`IOS_SIM_MIN_FREE_PCT` (default 20) % free (`IOS_SIM_RESOURCE_GUARD=0` turns both off).
`make ios-prune` frees disk from finished work: the simulator clones of worktrees that are gone,
or merged (into `origin/main`, or `IOS_PRUNE_BASE`, or a merged pull request), unused and idle for
`IOS_PRUNE_IDLE_HOURS` (default 3), with those worktrees' `ios/build` and `QuickrKit/.build`,
and unavailable simulators; never a booted or held simulator, a base device or this worktree.
`IOS_PRUNE_DRY_RUN=1` (or `--dry-run`) only lists what it would remove. `make ios-script-test` tests all of this (no
Xcode needed).

`simctl openurl` with the `quickr://` scheme shows a system "Open in trackR?"
alert, which stays on screen until tapped. Reboot the simulator (or tap it)
before taking screenshots.

## Package versions

Once `QuickrKit` has remote dependencies (GRDB in M1), **one** lockfile is
tracked: `ios/QuickrKit/Package.resolved`. Host SwiftPM (`swift test`) and Xcode
both resolve from it:

- Xcode 27 seeds its resolution from a local package's lockfile. Verified with a
  GRDB probe: it checked out the pinned older version, not the newest match.
- `make ios-gen` also copies it into the generated, gitignored
  `quickR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
- Builds run with `-onlyUsePackageVersionsFromResolvedFile` and `swift test`
  with `--only-use-versions-from-resolved-file`, so a pin that no longer
  satisfies `Package.swift` fails the build instead of silently moving.
- After the Xcode runs, `check-ios` and `ios-check-ci` check that Xcode's
  workspace pins still match the tracked file (`scripts/resolved-check.sh`).

To add or bump a dependency, edit `QuickrKit/Package.swift`, run
`make ios-resolve` (it runs `swift package update`, regenerates, and checks that
Xcode resolves to the same pins), then commit `ios/QuickrKit/Package.resolved`.

## Layout

```
ios/
  project.yml            XcodeGen spec: targets, entitlements, Info.plist keys, scheme, test plans
  Config/Shared.xcconfig optional-includes Local.xcconfig (DEVELOPMENT_TEAM etc.)
  QuickrKit/             Swift package (tools 6.2): QuickrCore, QuickrData, QuickrUI (iOS only),
                         QuickrTestSupport and ProcessHelper (test-only) + tests
  App/                   QuickR app target (bundle id com.bahumia.quickr)
  AppTests/              QuickRTests (unit, hosted in the app)
  UITests/               QuickRUITests
  Widgets/               QuickRWidgets extension (com.bahumia.quickr.widgets)
  NotificationService/   QuickRNotificationService (com.bahumia.quickr.notification-service)
  TestPlans/             Unit.xctestplan (app + package tests), UI.xctestplan
  scripts/               the shell behind `make ios-*`
```

Generated and gitignored: `quickR.xcodeproj`, the targets' `Info.plist` and
`.entitlements` files, `build/`, `Local.xcconfig`. Edit `project.yml`, then
`make ios-gen`.

The app and both extensions share the App Group `group.com.bahumia.quickr` and
the keychain group `$(AppIdentifierPrefix)com.bahumia.quickr.shared`.
The app alone also has `aps-environment: development`, for APNs (see
[TestFlight](#testflight) for production).

The test plans reference targets by XcodeGen's deterministic ids. If a test
target is renamed or added, regenerate and update the `identifier` in the
`.xctestplan` from `project.pbxproj`.

## Data layer: Swift 6 and GRDB

`QuickrData` uses GRDB 7 (pinned in `QuickrKit/Package.resolved`). The app, the
widget extension and the NSE all link it; each has a `StoreLink.swift` that
opens a pool and reads through a repository, and `QuickRTests` runs the app's
copy on the simulator. The rules, so the three processes and every work package
use one pattern:

- **Connections.** One `DatabasePool` (WAL) per store file per process, opened
  with `StoreDatabase.openPool(at:)` and its `configuration(label:)` (busy
  timeout for the other processes). `DatabasePool`, `DatabaseQueue` and
  `any DatabaseReader`/`DatabaseWriter` are `Sendable`, so a pool can be shared
  by any actor or task. Tests use `TestDatabase.store()`/`registry()`
  (in-memory, real migrators); multi-process tests use files.
- **Repositories** are `Sendable` structs holding `any DatabaseReader` (or
  `DatabaseWriter`), behind the protocols in
  `QuickrData/Contracts/Repositories.swift`. Their methods are `async` and call
  `try await reader.read { db in ... }` / `writer.write { db in ... }`: the
  database work runs on GRDB's own queue, never on the caller's executor (in
  particular not the main actor). `GRDBSyncStateRepository` is the template.
- **Values out, never records or rows.** Closures build `Sendable` value types
  (QuickrCore models, `StoreRecords`) inside the read and return them. `Row`,
  `Database` and statements never escape a closure.
- **No awaits inside a transaction.** A closure passed to `read`/`write` is
  synchronous; network calls, lease waits and `UNUserNotificationCenter` calls
  happen before or after it (sync-protocol.md §5.2 rule 3). The one exception is
  the synchronous `setNotificationCategories`, called inside the registry write
  (notifications.md §5.2).
- **Columns.** Instants are `REAL` Unix seconds, converted with
  `Date(timeIntervalSince1970:)` (never GRDB's default `Date` string encoding);
  lease-time deadlines are `(boot_id, ct)` pairs; ids are lowercase UUID strings
  (`UUID.wireString`). The schema and its conventions are in `StoreSchema.swift`
  (store) and the same file's `RegistrySchema` (registry).
- **Migrations** are `StoreSchema.migrator()` and `RegistrySchema.migrator()`;
  any process may run them. They are append-only once a build ships.

API contracts live next to the schema: wire DTOs (`*DTO.swift`, explicit
`CodingKeys`, no key strategy), `WireCoding` (dates in with 0–6 fractional
digits and `Z` or an offset, out as UTC with `+00:00`), and the `Endpoints`
table keyed by `operationId`. `FixtureCoverageTests` decodes every
`shared/fixtures/api/*.json` through it, so a new fixture without a DTO fails
`swift test`.

`QuickrTestSupport` (test targets only) has `Fixtures` (reads `shared/fixtures`
from the checkout via `#filePath`, on the Mac and the simulator;
`QUICKR_FIXTURES_DIR` overrides), `FakeTransport`, `FakeClock`,
`FakeLeaseClock`, `FakeNotificationCenter` and `TestDatabase`. `ProcessHelper`
is the child process for the multi-process tests
(`swift run ProcessHelper version`).

## App Intents

- **Declared once, in the package.** `TopicEntity`, its query, `LogEntryIntent`
  and `SelectTopicIntent` live in `QuickrData/Intents`. Xcode merges a static
  library's intents metadata into every binary that links it, so the app and
  the widget extension get them with no extra declaration.
- **No `AppIntentsPackage`** (contrary to research/02 §1 and 04). On iOS 26.0,
  linkd resolves an `includedPackages` entry against the binary's _imported_
  symbols. A static library's never are, so linkd logs "did not match any
  imported symbol" and drops all of the bundle's intents: no App Shortcuts, and
  widgets that can't be configured. iOS 27 accepts it, which is why this only
  shows on the 26.0 simulator. `IntentMetadataTests` fails if an
  `extract.packagedata` reappears.
- **`AppShortcutsProvider`** exists only in the app (`QuickRShortcuts`).
- **Data source.** Queries read the repository registered with
  `IntentTopicSource.register(_:)`. Each process registers it at launch
  (`QuickRApp.init`, the `WidgetBundle` init), and an unregistered query throws.
  This is not `@Dependency`, which traps outside the system's intent flow
  (timeline providers, tests).
- **Metadata.** Xcode writes `Metadata.appintents` into the app and every
  extension that _links_ `QuickrData`, the NSE included (harmless: an NSE is
  never an intent executor). linkd merges them all under the app's bundle id;
  extensions have no metadata identity of their own. `ENABLE_DEBUG_DYLIB` is off
  because the Xcode 27 debug/preview dylibs race on the linker's dependency file
  and silently skip extraction (`project.yml`). An incremental build that reruns
  extraction but not phrase training can also leave the app's metadata without
  `nlu/` and `root.ssu.yaml`, so clean-build before judging Siri phrases.
- **Tests.**
  - `IntentMetadataTests` (Unit plan, every runtime) checks both bundles'
    metadata.
  - `IntentResolutionTests` (`QuickRIntentsTests`, `Intents` plan) runs the
    queries and intents through AppIntentsTesting:
    `IntentDefinitions(bundleIdentifier: "com.bahumia.quickr")`, then
    `entities[...]`, `intents[...].makeIntent(...).run()`. AppIntentsTesting
    needs iOS 27 or newer. The separate Intents plan runs on every supported
    destination (`ios/scripts/test.sh Intents <sim>`).
  - `WidgetGalleryTests` (`Widgets` plan, on demand:
    `ios/scripts/widget-proof.sh <sim>`) adds the widget from SpringBoard's
    gallery, picks a topic from the extension's query and checks the widget
    renders it. It removes its widgets at both ends. It is skipped in the UI
    plan and kept out of `check-ios` because SpringBoard automation sometimes
    stalls indefinitely (an accessibility snapshot that never returns), which
    XCTest's test timeouts don't catch. Run it when intents, the widget or
    their metadata change; the script enforces a wall-clock limit. If it
    stalls, erase the simulator and rerun.

## Integration tests

`make ios-integration` runs the sync integration suite (gate G4 in
`docs/ios/specs/sync-protocol.md` §13.2) against real backends built from **this
worktree's** `backend/`. It needs docker, `curl` and `python3`. It brings the
stacks up, runs `ios/scripts/integration-smoke.sh` (the harness checking itself
with curl), then `swift test --filter QuickrDataIntegrationTests`, and tears
everything down on exit, pass or fail (`QUICKR_IT_KEEP=1` keeps the stacks up).
Until that target exists it says so and stops after the smoke test.

| Target                      | Does                                                                      |
| --------------------------- | ------------------------------------------------------------------------- |
| `make ios-integration`      | Up, smoke, integration tests, down                                        |
| `make ios-integration-up`   | Start (or restart clean) the stacks and write `ios/build/integration.env` |
| `make ios-integration-down` | Stop them and delete their data                                           |
| `make ios-sim-clone`        | Boot this worktree's own simulator (under the cap) and print its UDID     |

**What runs.** Compose project `quickr-it-<worktree dir>-<hash of its path>`,
from `docker-compose.integration.yml`. One throwaway Postgres (tmpfs) holds two
databases. Two backends run from the same image: **server a** and **server b**.
Each one has its own database, so the `server_id` and epoch differ.
`backend/tools/faultproxy.py` runs in front of them and routes to server a by
default. Every port is bound to 127.0.0.1.

**Ports.** Docker picks free host ports (`127.0.0.1::<container port>`) on every
start, and `integration-up.sh` reads them back with `docker compose port`, so
worktrees never race for ports and nothing collides with the dev stack (:8100,
:5433, :8080). Two worktrees can run at once. If startup fails or is interrupted
before the env file is written, `integration-up.sh` removes the stack again.

**`ios/build/integration.env`** holds `KEY=value` lines, one per line, with each
value shell-escaped (`printf %q`; URLs, ids and ports need no escaping). Source
it from a shell; prefer the environment over parsing it. `make ios-integration`
exports these variables to `swift test`:

| Variable                                | Value                                                                                                                             |
| --------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `QUICKR_IT_BASE_URL`                    | The proxy, e.g. `http://127.0.0.1:55012`. The app's server URL in tests. API paths start with `/api/v1`                           |
| `QUICKR_IT_BASE_URL_2`                  | Server b, directly (a different server)                                                                                           |
| `QUICKR_IT_DIRECT_URL`                  | Server a, directly (to check server state without going through the proxy rules)                                                  |
| `QUICKR_IT_PROXY_CONTROL_URL`           | The proxy's control API                                                                                                           |
| `QUICKR_IT_SERVER_ID` / `_2`            | `X-QuickR-Server-Id` of server a / b                                                                                              |
| `QUICKR_IT_ROTATE_EPOCH`                | Script path. Run it with `a` or `b` to rotate that server's epoch (S9, outbox 38)                                                 |
| `QUICKR_IT_PROJECT`, `QUICKR_IT_PORT_*` | Compose project name and raw ports                                                                                                |
| `QUICKR_IT_REQUIRED=1`                  | Set only by `make ios-integration`. When it is set, integration tests must **fail**, not skip, if the variables above are missing |

Plain `swift test` doesn't set these variables, so the integration tests skip
themselves there. Host `swift test` is the runner for the sync suite.

**End-to-end UI tests.** `make ios-uitest-e2e IOS_SIM=<udid>` starts the same
stacks and runs `EndToEndUITests` and `TapCountUITests` on the simulator. These
are the app against the real backend, with the server checked: chip → Undo,
offline → reconnect, links, same-as-last, and the design loop's tap counts. The
script passes the stack's URLs to the test runner as `TEST_RUNNER_QUICKR_IT_*`
(xcodebuild strips the prefix), with `QUICKR_IT_REQUIRED=1`. In the ordinary UI
plan these classes skip. `QUICKR_UIT_DEMO=1` also runs the demo scenarios, which
take the screenshots for `docs/ios/demo/m2`. A signal (Ctrl-C, TERM) stops the run
and still takes the stacks down. Results and tap counts:
[docs/ios/demo/m2/tap-counts.md](../docs/ios/demo/m2/tap-counts.md).

**Fault proxy control API** (JSON, at `QUICKR_IT_PROXY_CONTROL_URL`):

| Request                                            | Effect                                                                                                                             |
| -------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `POST /reset`                                      | Remove all rules (releasing held requests), clear the log, route back to server a. Call it in every test's setup                   |
| `POST /rules` (rule)                               | Add a rule, `201` with the rule (including its `id`); `400 {"error"}` if invalid                                                   |
| `GET /rules`, `GET /rules/{id}`                    | List the rules, or get one. Each rule shows `hits`, `waiting` (held right now), `exhausted` and `released`                         |
| `DELETE /rules`, `DELETE /rules/{id}`              | Remove the rules, or one (releasing its held requests)                                                                             |
| `POST /rules/{id}/release`                         | Let the rule's held requests (and any later ones) go to the server; returns `released_now`                                         |
| `GET /log`, `DELETE /log`                          | Get the log of every proxied request, or clear it (see below)                                                                      |
| `GET /upstream`, `PUT /upstream {"name":"a"\|"b"}` | Show the server the proxy routes to, or switch it. Switching to `b` makes "the URL now reaches a different server" (S8, outbox 49) |
| `GET /health`                                      | `{"ok": true}`                                                                                                                     |

A rule is
`{"action": ..., "method": "*", "path": "*", "sticky": false, "times": 1, ...}`.
`method` is matched case-insensitively. `path` is an `fnmatch` glob against the
path without its query string (`*` also matches `/`), e.g.
`/api/v1/topics/*/entries`. The first rule that matches and is not exhausted
applies. A rule applies `times` times (one-shot by default), or forever when
`sticky` is true. Every field is type-checked (integers must be JSON integers,
header values such as `retry_after` and `content_type` must not contain CR/LF),
and an invalid rule gets a JSON 400 and is not installed. The actions are:

| `action`         | Behaviour                                                                                                                                                                                                                                                                                                                                                                                                                      | Extra fields                                                                                                      |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------- |
| `pass`           | Forward unchanged (a counted no-op)                                                                                                                                                                                                                                                                                                                                                                                            |                                                                                                                   |
| `drop_response`  | Forward, wait for the server's full answer (it has committed), then reset the client connection. Outbox 59, "maybe delivered"                                                                                                                                                                                                                                                                                                  |                                                                                                                   |
| `drop_request`   | Reset the connection without forwarding                                                                                                                                                                                                                                                                                                                                                                                        |                                                                                                                   |
| `garble`         | Forward, then corrupt a **2xx** body. `Content-Length` stays correct, so the HTTP is valid and only the body is bad                                                                                                                                                                                                                                                                                                            | `garble`: `truncate` (default), `drop_field` (removes top-level `field`, default `revision`), `not_json`, `empty` |
| `captive`        | `200 text/html` captive-portal page, without forwarding                                                                                                                                                                                                                                                                                                                                                                        | `body`, `content_type`                                                                                            |
| `status`         | Answer `status` (default 503) without forwarding                                                                                                                                                                                                                                                                                                                                                                               | `status`, `retry_after`, `body`, `content_type`                                                                   |
| `strip_identity` | Forward, then remove `X-QuickR-Server-Id` and `X-QuickR-Epoch`                                                                                                                                                                                                                                                                                                                                                                 |                                                                                                                   |
| `access`         | Cloudflare Access with a Service Auth policy (use `sticky`): forward only requests carrying `CF-Access-Client-Id`/`-Secret` equal to the rule's, swapped for a fake `Cf-Access-Jwt-Assertion`; refuse the rest with a `302` to a login page, or, with `strict`, a `403` when a wrong token was sent (no token is still a `302`). The log entry gets `"access": "granted"` or `"denied"`. See docs/hosting/cloudflare-access.md | `client_id`, `client_secret` (both required), `strict`                                                            |
| `delay`          | Sleep `delay_ms`, then forward                                                                                                                                                                                                                                                                                                                                                                                                 | `delay_ms`, `phase`: `request` (before the server sees it, the default) or `response` (after it commits)          |
| `hold`           | Park the request **before** it reaches the server until `POST /rules/{id}/release`. The request still reaches the server after the client has given up. This is the deterministic "POST delayed in the network" of outbox 12 and 51                                                                                                                                                                                            | Poll `GET /rules/{id}` until `waiting` ≥ 1                                                                        |

Each **log** entry is
`{"seq", "at", "method", "path" (with query), "rule", "action", "upstream" ("a"/"b", or null if never forwarded), "upstream_status" (the server's status, or null), "status" (what the client got, or null), "state"}`.
`state` is one of `in_flight`, `held`, `responded`, `dropped` or `client_gone`.
To count what really reached the server (for example outbox 32: exactly 3
PATCHes), filter on `upstream_status != null`.

**Simulators.** Parallel worktrees must not share a simulator: one worktree's
`ios-test` would erase or relaunch the app under another one's UI test. Each WP
should use its own device:

```sh
make ios-test                                    # this worktree's minimum simulator
make ios-uitest IOS_SIM="$(ios/scripts/sim-clone.sh @current)"
ios/scripts/sim-clone.sh --delete               # when the worktree is done
```

The clone is named `<source> <worktree dir>-<hash of its canonical path>`, so
running the script again finds the same device, and `--delete` can only ever
remove this worktree's clone. A kernel advisory lock (`lockf` on fd 9)
serialises concurrent runs. The OS drops it when the last process holding fd 9
exits or dies: the script and any child that inherited the descriptor. If the
source simulator is shut down, the script copies it with `simctl clone`. If it
is booted (in use), the script never touches it and creates a fresh device with
the same device type and runtime instead.

## TestFlight

`make ios-testflight` archives the app (Release, any iOS device), signs it
automatically and uploads it to App Store Connect, where it becomes a
TestFlight build. Signing and the upload both go through an App Store Connect
API key, so no Apple ID sign-in is needed in Xcode. `make ios-testflight-dry-run`
needs no credentials: it builds the same archive with signing off
(`CODE_SIGNING_ALLOWED=NO`), checks that every bundle in it carries the build
number, writes the export options, and prints the export and upload it would
run. Output goes to `ios/build/testflight/<version>-<build>/`.

**Build number.** Every upload needs a new `CFBundleVersion` for the same
version. The script sets it on all three bundles (the app and both extensions
must match) from `TESTFLIGHT_BUILD_NUMBER`, else from the UTC time as
`YYYYMMDD.HHMMSS`, which increases with the clock. A number already archived
in `ios/build/testflight` is refused, as App Store Connect would refuse it
again. Nothing in the repo changes. The version
shown to testers is `MARKETING_VERSION` in `project.yml`; bump it there for a
new release.

**Credentials.** Four values, from the environment or from `ios/testflight.env`
(gitignored; copy `ios/testflight.env.example`). The environment wins. The
file is read as plain `KEY=VALUE` lines and never run. `DEVELOPMENT_TEAM` is
also read from `ios/Local.xcconfig`. A run without all four stops before
building and names what is missing or malformed. The script prints the IDs
only redacted (`********AB`). It filters them out of xcodebuild's output before
anything logs it, and turns off shell tracing (`bash -x`). It refuses a key file
that git tracks, or one inside the repo that isn't ignored (`*.p8` is ignored
repo-wide). xcodebuild takes the IDs and the key's path as arguments, so while
it runs they are visible to `ps` on this Mac, though the key itself is not.

| Variable           | What it is                                        |
| ------------------ | ------------------------------------------------- |
| `DEVELOPMENT_TEAM` | Your Team ID (10 characters)                      |
| `ASC_KEY_ID`       | The API key's Key ID (10 characters)              |
| `ASC_ISSUER_ID`    | The Issuer ID shown above the keys list (a UUID)  |
| `ASC_KEY_PATH`     | Path to the downloaded `AuthKey_<Key ID>.p8` file |

### What you need to provide

1. **Apple Developer Program membership** (H3), and its **Team ID**: on
   developer.apple.com, Account ▸ Membership details.
2. **The app record** in App Store Connect (H7): Apps ▸ + ▸ New App, platform
   iOS, bundle ID `com.bahumia.quickr`, any name, SKU and primary language. If
   the bundle ID isn't offered, register it first under Certificates,
   Identifiers & Profiles ▸ Identifiers, or run one signed device build
   (automatic signing registers it). Automatic signing registers the extensions'
   IDs (`com.bahumia.quickr.widgets`, `com.bahumia.quickr.notification-service`),
   the App Group `group.com.bahumia.quickr` and keychain sharing.
3. **A Team API key**: Users and Access ▸ Integrations ▸ App Store Connect API ▸
   Team Keys ▸ +. Use the **Admin** role: automatic signing creates the
   distribution certificate and the App Store profiles, and lesser roles may be
   refused that. Note the **Key ID** and the **Issuer ID**.
4. **The key file**: download `AuthKey_<Key ID>.p8`. It can be downloaded
   once only. Keep it outside the repo, for example in
   `~/.appstoreconnect/private_keys/` with `chmod 600`, and don't send it
   anywhere. Revoke it in the same screen if it leaks.
5. **Export compliance**: nothing to do. The app's `info` in `project.yml` sets
   `ITSAppUsesNonExemptEncryption: false`, because its only encryption is the
   OS's own (TLS through URLSession, the Keychain), which is exempt. App Store
   Connect then doesn't ask about it for each build. If the app ever adds its
   own cryptography, change it to `true` and answer the questions there.
6. **Testers**: TestFlight ▸ Internal Testing ▸ + adds a group. Add yourself, then
   install the TestFlight app on the phone.

Then fill in `ios/testflight.env`, run `make ios-testflight-dry-run` to check
the archive, and run `make ios-testflight`. A build shows under TestFlight once
App Store Connect has processed it, usually within minutes.

**Push environment.** The app's entitlements say `aps-environment: development`,
which is what a signed device build uses (APNs sandbox). Exporting for App Store
Connect re-signs the app with the App Store distribution profile, whose
`aps-environment` is `production`, so the build TestFlight gets uses production
APNs. Nothing in the repo changes for it. Simulator and unsigned builds ignore
the entitlement. The app tells the two apart at run time (an App Store or
TestFlight build has no `embedded.mobileprovision`; notifications.md §9.1). To
see it for yourself once, export to a folder instead of uploading. Copy the
export options with `destination` set to `export` and run `xcodebuild -exportArchive`
with them. Then unzip the `.ipa` and run
`codesign -d --entitlements - Payload/QuickR.app`.

**Portrait only needs `UIRequiresFullScreen`.** The app is iPhone-only and
portrait by design. App Store validation with the iOS 27 SDK refuses a bundle that
doesn't support all four orientations unless it opts out of multitasking resizing
("include all orientations to support iPad multitasking"). So the app's `info` in
`project.yml` sets `UIRequiresFullScreen: true`, even though iOS 26 deprecates the
key. The script checks the archive for this, so a dry run fails before an upload
would, and `tests/testflight-test.sh` checks `project.yml`. To support more
orientations, list all four and drop the key.

**The system rsync for packaging.** Xcode's IPA packaging (in the export) runs
whichever `rsync` comes first in `PATH`. Homebrew's or MacPorts' rsync 3.x rejects
Xcode's options with "syntax or usage error (code 1)". So the script links
`/usr/bin/rsync` into `ios/build/testflight/.bin` and puts that directory first in
`PATH` for its own run. It holds only that one link, so every other tool resolves
as usual. Without a `/usr/bin/rsync` the script warns and leaves `PATH` alone.
Nothing on the machine changes.

### Uploading from CI

`.github/workflows/testflight.yml` runs `make ios-testflight` when a `v*` tag
is pushed. It runs on GitHub's `xcode-27` image (public preview) with Xcode
27.1, the same build (27A9275) the local uploads used, and stops if the image
has changed it. The build number is the UTC time, as for a
local run.

The credentials live in a GitHub environment named `testflight`, which only the
upload job enters:

| Name               | Kind     | Value                                       |
| ------------------ | -------- | ------------------------------------------- |
| `ASC_KEY_ID`       | secret   | The API key's Key ID                        |
| `ASC_ISSUER_ID`    | secret   | The Issuer ID                               |
| `ASC_KEY_P8`       | secret   | The whole contents of `AuthKey_<Key ID>.p8` |
| `DEVELOPMENT_TEAM` | variable | The Team ID                                 |

The job writes `ASC_KEY_P8` to a mode-600 file under `$RUNNER_TEMP` (that is
`ASC_KEY_PATH`) and deletes it at the end, even after a failure. The workflow
never runs on pull requests, so a fork's code never sees the key. One run goes
at a time, and a run in progress is never cancelled (a newer queued run
replaces an older queued one).

**Who reaches the key.** The upload runs the Makefile and `testflight.sh` of
the ref it starts on, and a branch can edit the workflow too, so the workflow
alone can't keep the key from code someone pushed. Two settings do:

1. Settings ▸ Environments ▸ `testflight` ▸ Deployment branches and tags:
   **Selected branches and tags**, with the tag pattern `v*` only. The job runs
   only for a `v*` tag; started anywhere else, it fails before its first step.
2. Settings ▸ Rules ▸ Rulesets: a tag ruleset for `v*` that lets only admins
   create, update or delete those tags.

So only an admin's `v*` tag reaches the key. There is no required reviewer on
the environment: in a single-owner repo it would only add a manual approval to
every release, and the tag ruleset already limits uploads to the owner.
Run workflow (dispatch) without `dry_run` uploads only when run on a `v*` tag,
for example to retry a release; on a branch it fails at the environment.

**Dry run.** Run workflow with `dry_run` ticked archives unsigned
(`make ios-testflight-dry-run`). It runs in a separate job outside the
environment, so it needs no secrets.

**Recording the build.** After an upload, a second job opens a PR that adds the
build (number and commit) to `compat/supported-clients.json`, so the compat gate
keeps checking the server against it (docs/ios/specs/compatibility.md §5). It
is the only job that can write to the repo. Two repository settings are needed:

- Settings ▸ Actions ▸ General ▸ "Allow GitHub Actions to create and approve
  pull requests".
- The variable `TESTFLIGHT_RECORD_BASE`: the branch the PR targets, whose
  `compat/supported-clients.json` lists the builds. Unset, it is the default
  branch.

GitHub starts no workflows for a PR opened with the workflow's own token, so
close and reopen the PR to run its required checks.

## CI

`.github/workflows/ios.yml` runs on `xcode-27` with Xcode 27.1 pinned through
`DEVELOPER_DIR`, and downloads a pinned, checksummed xcodegen release. It runs
on a push to `main` or `feat/ios-app`, on a pull request (opened, reopened,
ready for review, new commits) and on a manual dispatch. Four jobs:

- `ios changes` decides whether a PR touched `ios/`, `shared/fixtures/`, the
  `Makefile` or the workflow itself. A push or a dispatch always counts as a
  change, so every commit on `main` gets a gate of its own (a `v*` tag deploys
  only from a commit whose gates passed).
- `script tests`: `make ios-script-test`, beside the two jobs below. On a PR it
  runs only when `ios/scripts/`, `ios/project.yml`, the `Makefile` or the
  workflow changed.
- `swift test` (host): `ios/scripts/swift-test.sh`
  (QuickrKit under a strict one-thread cooperative pool), `timing-test.sh`
  (TimingTests and MultiProcessTests, alone and one at a time) and the
  lifecycle tests (`QUICKR_LIFECYCLE_TESTS=1`, GRDB suspension, in a `swift
  test` process of their own).
- `build + Unit plan`: `make ios-check-ci`: xcodegen, then the build and the
  Unit plan, using the configured model. It should run on the deployment floor,
  and does when `IOS_CI_RUNTIME` is unset; `ios.yml` sets it to 27.2 while the
  runner image's iOS 27.0 runtime is broken
  (https://github.com/Richard-Lynch/quickr/issues/475). The named runtime must
  be installed: nothing is downloaded and nothing else is tried. A cold
  package fetch runs first, in a call of its own, and the simulator boots in
  the background while the build runs (`IOS_SIM_PREBOOT=1`). When the watchdog
  kills a test run for silence, `scripts/hang-evidence.sh` first writes what the
  hang looks like next to the result bundle (`hang-evidence-<attempt>/`: the tests
  that started and never finished, stack samples of xcodebuild and the test host,
  the simulator's log, the Mac's load), and the tests are retried once on the same
  build (`IOS_TEST_HANG_RETRIES=1`); the job summary says so, and the evidence is
  uploaded either way. A second hang fails the job, and a hang after a test
  had failed is not retried. While CI is on iOS 27.2, a run whose every failure
  is a test that ran out of its time limit is retried once too
  (`IOS_TEST_TIME_LIMIT_RETRIES=1`); any other failure or a crash beside them, or
  a restart of the test host that no time limit preceded, is final (the rule is
  in `scripts/unfinished-tests.py`), and the two retries share one count. A
  retry counts only if it executed at least as many tests as had started
  before it, and any attempt that ends with status 0 and no test's result
  fails the plan. `IOS_CI_DIAG=1` prints the runner's size and, every
  30 s, its load (`ios-diag:` lines); the job summary gets a table of how long
  each phase took.

`.github/workflows/ios-diag.yml` is a short loop for looking at the Unit
plan on the runner, not a gate, and only on a manual dispatch (`gh workflow run
ios-diag.yml`): it builds the plan once (cached by the iOS sources), then runs
only the tests on two runners side by side, on the deployment floor and on
iOS 27.2, each with the diagnostics above and within 24 minutes.
  The xcresult is uploaded when it fails.

All three are skipped on a draft PR; the two slow jobs also on a PR without
iOS changes. `ios gate` always runs and is the check branch protection requires
on `main` (with `backend`, `frontend`, `docker` and `compat gate`): it
fails on a draft-time run, when the path check failed, or when a job
failed, and passes a skipped job only when the path check said to skip it. The required checks and
the compat gate are in docs/ios/specs/compatibility.md §4.

## Interactive loop

`.mobilebuildmcp/config.yaml` points MobileBuildMCP at `ios/quickR.xcodeproj`,
scheme `QuickR`. Select the simulator from `make ios-sim-clone`. Run `make ios-gen` first. The
`make` targets stay the canonical, reproducible path.
