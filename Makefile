# Common developer tasks. `make help` lists them.
SHELL := /bin/bash
BACKEND := cd backend && unset VIRTUAL_ENV && export PYTHONPATH=. &&
FRONTEND := cd frontend &&

.PHONY: help
help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

.PHONY: install
install: ## Install backend + frontend dependencies
	$(BACKEND) uv sync
	$(FRONTEND) pnpm install

.PHONY: db
db: ## Start Postgres only (localhost:5433)
	docker compose up -d --wait db

.PHONY: migrate
migrate: ## Apply database migrations
	$(BACKEND) uv run alembic upgrade head

.PHONY: migration
migration: ## Autogenerate a migration: make migration m="message"
	$(BACKEND) uv run alembic revision --autogenerate -m "$(m)"

.PHONY: api
api: ## Run the API with reload on :8100
	$(BACKEND) uv run uvicorn app.main:app --reload --port 8100

.PHONY: web
web: ## Run the Vite dev server on :5180
	$(FRONTEND) pnpm dev

.PHONY: seed
seed: ## Load demo topics and entries
	$(BACKEND) uv run python scripts/seed.py

.PHONY: rotate-epoch
rotate-epoch: ## New change-feed epoch (run after a DB restore/reset; clients resync)
	$(BACKEND) uv run python scripts/rotate_epoch.py

.PHONY: rotate-epoch-docker
rotate-epoch-docker: ## rotate-epoch against the docker stack
	docker compose exec backend python scripts/rotate_epoch.py

.PHONY: send-reminder
send-reminder: ## Send a topic's real reminder now, a test send: make send-reminder t=<slug|id> [a="--dry-run --channel apns"]
	$(BACKEND) uv run python scripts/send_reminder.py "$(t)" $(a)

.PHONY: send-reminder-docker
send-reminder-docker: ## send-reminder against the docker stack
	docker compose exec backend python scripts/send_reminder.py "$(t)" $(a)

.PHONY: vapid
vapid: ## Print a fresh VAPID key pair for QUICKR_VAPID_PRIVATE_KEY / QUICKR_VAPID_PUBLIC_KEY
	$(BACKEND) uv run python -c "from app.services.push import generate_vapid_keys as g; k = g(); print(f'QUICKR_VAPID_PRIVATE_KEY={k.private_key}'); print(f'QUICKR_VAPID_PUBLIC_KEY={k.public_key}')"

.PHONY: notebook
notebook: ## Open the API exploration notebook (needs the API on :8100; QUICKR_API overrides)
	$(BACKEND) uv run --group notebook jupyter lab notebooks/explore_api.ipynb

.PHONY: openapi
openapi: ## Regenerate openapi.json from the FastAPI app
	$(BACKEND) uv run python scripts/export_openapi.py ../openapi.json

.PHONY: client
client: openapi ## Regenerate spec + typed TS client/zod schemas
	$(FRONTEND) pnpm gen:api

.PHONY: api-level
api-level: ## Copy shared/api-level.json into each component that reads it (docs/specs/client-versions.md §2)
	cp shared/api-level.json backend/app/api_level.json
	cp shared/api-level.json frontend/src/api/apiLevel.json
	python3 ios/scripts/gen-api-level.py

.PHONY: themes
themes: ## Generate the app-theme files (CSS, TS, iOS colour catalogue, fixture) from shared/themes.json (docs/specs/themes.md §2)
	python3 scripts/gen-themes.py

.PHONY: icons
icons: ## Render the app icons (iOS sets and previews, PWA favicon and PNGs) from shared/icons.json (docs/specs/themes.md §4.3; needs rsvg-convert and magick)
	$(IOS_SCRIPTS)/icons.sh
	$(FRONTEND) pnpm gen:icons

.PHONY: check-themes
check-themes: ## The generated theme and icon text files are fresh, and the generators' own tests pass
	python3 scripts/gen-themes.py --check
	python3 scripts/gen-icons.py --check
	python3 -m unittest discover -s scripts -p 'test_*.py'

.PHONY: vectors
vectors: ## Regenerate shared/fixtures (due, quick-log, answer-text, notification, APNs payload, action-entry-id, home, entries, stats, builder, schedule, builder-UI, run-fold, run-backdate, timing-stats, duration-format, Live Activity, timer-expression, appearance and entry-summary vectors, API response fixtures) and the iOS casefold table
	$(BACKEND) QUICKR_UPDATE_VECTORS=1 uv run pytest -q tests/test_due_vectors.py tests/test_quicklog_vectors.py \
		tests/test_answer_text_vectors.py tests/test_notification_vectors.py tests/test_apns_payload_vectors.py \
		tests/test_action_entry_id_vectors.py \
		tests/test_home_vectors.py tests/test_entries_vectors.py tests/test_stats_vectors.py tests/test_builder_vectors.py \
		tests/test_run_fold_vectors.py tests/test_run_backdate_vectors.py tests/test_timing_stats_vectors.py tests/test_duration_vectors.py \
		tests/test_live_activity_vectors.py tests/test_timer_expr_vectors.py tests/test_appearance_vectors.py \
		tests/test_entry_summary_vectors.py \
		tests/test_api_fixtures.py
	$(FRONTEND) QUICKR_UPDATE_VECTORS=1 pnpm exec vitest run src/lib/home.vectors.test.ts
	$(FRONTEND) QUICKR_UPDATE_VECTORS=1 pnpm exec vitest run src/lib/entries.vectors.test.ts
	$(FRONTEND) QUICKR_UPDATE_VECTORS=1 pnpm exec vitest run src/components/charts/stats.vectors.test.ts
	$(FRONTEND) QUICKR_UPDATE_VECTORS=1 pnpm exec vitest run src/lib/schedule.vectors.test.ts
	$(FRONTEND) QUICKR_UPDATE_VECTORS=1 pnpm exec vitest run src/lib/builderUi.vectors.test.ts
	$(FRONTEND) QUICKR_UPDATE_VECTORS=1 pnpm exec vitest run src/lib/builder.vectors.test.ts

# The database pytest and the migration check use: $QUICKR_TEST_DATABASE_URL if set, else
# quickr_test, or quickr_test_<worktree>_<path hash> in a git worktree (backend/tools/test_database.py).
ifdef QUICKR_TEST_DATABASE_URL
export QUICKR_TEST_DATABASE_URL
endif
TEST_DB := $(BACKEND) uv run python -m tools.test_database

.PHONY: check
check: check-backend check-frontend ## Backend + frontend checks (ci.yml minus the docker smoke test; iOS gate: check-ios, compat gate: compat.yml)

.PHONY: check-backend
check-backend: ## Backend: lint, types, openapi.json freshness, pytest, migrations match models
	$(BACKEND) uv run ruff check . && uv run ruff format --check . && uv run mypy app scripts tools tests
	@$(MAKE) --no-print-directory check-openapi
	$(BACKEND) uv run pytest -q
	@$(MAKE) --no-print-directory check-migrations

.PHONY: check-openapi
check-openapi: ## openapi.json matches the FastAPI app
	$(BACKEND) out=$$(mktemp) && uv run python scripts/export_openapi.py "$$out" > /dev/null && \
		{ diff -u ../openapi.json "$$out" || { echo "openapi.json is stale - run 'make openapi'"; exit 1; }; }

.PHONY: check-migrations
check-migrations: ## Migrate the test database to head and check the models need no new migration
	$(BACKEND) export QUICKR_DATABASE_URL="$$(uv run python -m tools.test_database ensure)" && uv run alembic upgrade head && uv run alembic check

.PHONY: test-db-reset
test-db-reset: ## Drop this checkout's test database (e.g. migrated before an in-place migration edit); tests recreate it
	$(TEST_DB) reset

.PHONY: test-db-prune
test-db-prune: ## Drop peer test databases crashed runs left (this checkout's, unused, over 1 h old; all=1: every checkout's)
	$(TEST_DB) prune-peers $(if $(all),--all)

.PHONY: check-frontend
check-frontend: ## Frontend: generated client and theme freshness, format, lint, types, tests, build
	@$(MAKE) --no-print-directory check-client
	@$(MAKE) --no-print-directory check-themes
	$(FRONTEND) pnpm format:check && pnpm lint && pnpm typecheck && pnpm test && pnpm build

.PHONY: check-client
check-client: ## src/client matches openapi.json (regenerates it in place, like CI)
	$(FRONTEND) before=$$(mktemp -d) && cp -R src/client "$$before" && pnpm -s gen:api > /dev/null && \
		{ diff -r "$$before/client" src/client || { echo "src/client is stale - run 'make client'"; exit 1; }; }

.PHONY: fmt
fmt: ## Auto-format everything
	$(BACKEND) uv run ruff check --fix . && uv run ruff format .
	$(FRONTEND) pnpm format

.PHONY: up
up: ## Build and run the full stack in docker (web on :8080)
	docker compose up -d --build --wait

.PHONY: down
down: ## Stop the docker stack
	docker compose down

.PHONY: cleanup
cleanup: ## Stop what this worktree started: its iOS simulator clone and the docker stack (see the agent-cleanup skill)
	@$(IOS_SCRIPTS)/sim-clone.sh --delete "$(IOS_SIM_MIN)" || echo "cleanup: no simulator clone removed for this worktree (none, or no Xcode here)"
	@first="$$(docker compose ps -q 2>/dev/null | head -1)"; \
	if [ -z "$$first" ]; then echo "cleanup: no docker stack running"; exit 0; fi; \
	owner="$$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' "$$first")"; \
	if [ "$$owner" = "$(CURDIR)" ]; then docker compose down; \
	else echo "cleanup: the docker stack was started from $$owner, not this worktree; left running"; fi

.PHONY: seed-docker
seed-docker: ## Load demo data into the docker stack
	docker compose exec backend python scripts/seed.py

# --- iOS (ios/). Needs full Xcode 27.x and xcodegen; every target checks first and fails fast.
# Not part of `make check`, which stays Xcode-free. Logic lives in ios/scripts/. See ios/README.md.
IOS_SIM_MIN ?= @minimum
IOS_SIM_CUR ?= @current
IOS_SIM ?= $(IOS_SIM_MIN)
# Each target's device is "defaulted" when the variable it uses wasn't set (on the command line
# or in the environment): ios-test and check-ios's first runtime use IOS_SIM_MIN, check-ios's
# second IOS_SIM_CUR, ios-uitest and ios-sim-run IOS_SIM (which defaults to IOS_SIM_MIN, so
# setting either counts). Default roles use this worktree's own device (target_sim_udid in common.sh).
ios_sim_set = $(filter-out undefined default file,$(origin $(1)))
IOS_TEST_SIM_DEFAULTED := $(if $(call ios_sim_set,IOS_SIM_MIN),0,1)
IOS_CUR_SIM_DEFAULTED := $(if $(call ios_sim_set,IOS_SIM_CUR),0,1)
IOS_SIM_DEFAULTED := $(if $(call ios_sim_set,IOS_SIM)$(call ios_sim_set,IOS_SIM_MIN),0,1)
# Optional model override for ios-check-ci, which requires the deployment floor whatever the model.
IOS_SIM_CI ?=
IOS_SCRIPTS := ios/scripts

.PHONY: ios-gen
ios-gen: ## iOS: generate ios/quickR.xcodeproj from project.yml
	@$(IOS_SCRIPTS)/gen.sh

.PHONY: ios-build
ios-build: ios-gen ## iOS: simulator Debug build (IOS_SIM=name or UDID)
	@$(IOS_SCRIPTS)/build.sh "$(IOS_SIM)"

.PHONY: ios-core-test
ios-core-test: ## iOS: swift test for ios/QuickrKit on the Mac, strict pool; skips the real-time tests (ios-timing-test)
	@$(IOS_SCRIPTS)/require-xcode.sh
	@$(IOS_SCRIPTS)/swift-test.sh

.PHONY: ios-release-test-build
ios-release-test-build: ## iOS: QuickrKit and its tests compile in Release (QUICKR_PERF/DEBUG guards, compiled-out probes)
	@$(IOS_SCRIPTS)/require-xcode.sh
	@# `swift test`, not `swift build --build-tests`: only it builds Release with testability, which the @testable test files need.
	cd ios/QuickrKit && swift test -c release --list-tests > /dev/null && echo "ios-release-test-build: Release builds with its tests"

.PHONY: ios-timing-test
ios-timing-test: ## iOS: the real-time tests (TimingTests, MultiProcessTests) alone and one at a time, normal pool
	@$(IOS_SCRIPTS)/require-xcode.sh
	@$(IOS_SCRIPTS)/timing-test.sh

.PHONY: ios-lifecycle-test
ios-lifecycle-test: ## iOS: the GRDB-suspension lifecycle tests, alone in their own swift test process (swift test skips them)
	@$(IOS_SCRIPTS)/require-xcode.sh
	@QUICKR_LIFECYCLE_TESTS=1 $(IOS_SCRIPTS)/swift-test.sh --filter QuickrLifecycleTests --no-parallel

.PHONY: ios-mp-test
ios-mp-test: ## iOS: the multi-process tests alone, serially, IOS_MP_RUNS times (default 1); ios-timing-test runs them too
	@$(IOS_SCRIPTS)/require-xcode.sh
	@for run in $$(seq 1 $${IOS_MP_RUNS:-1}); do \
		echo "ios-mp-test: run $$run"; \
		$(IOS_SCRIPTS)/timing-test.sh MultiProcessTests || exit 1; \
	done

.PHONY: ios-resolve
ios-resolve: ## iOS: update package pins in ios/QuickrKit/Package.resolved and check Xcode matches
	@$(IOS_SCRIPTS)/resolve.sh

.PHONY: ios-test
ios-test: ios-gen ## iOS: Unit test plan on the minimum simulator (this worktree's device unless IOS_SIM_MIN is set)
	@IOS_SIM_DEFAULTED=$(IOS_TEST_SIM_DEFAULTED) $(IOS_SCRIPTS)/test.sh Unit "$(IOS_SIM_MIN)"

.PHONY: ios-uitest
ios-uitest: ios-gen ## iOS: UI test plan (IOS_SIM=name or UDID; default this worktree's clone)
	@IOS_SIM_DEFAULTED=$(IOS_SIM_DEFAULTED) $(IOS_SCRIPTS)/test.sh UI "$(IOS_SIM)"

.PHONY: ios-lint
ios-lint: ## iOS: swift-format lint (skips with a warning if swift-format is missing)
	@$(IOS_SCRIPTS)/lint.sh --optional

.PHONY: ios-fmt
ios-fmt: ## iOS: swift-format in place
	@$(IOS_SCRIPTS)/require-xcode.sh
	cd ios && xcrun swift-format format --in-place --recursive --parallel App AppTests UITests Widgets NotificationService QuickrKit

.PHONY: ios-runtime-audit
ios-runtime-audit: ## iOS: read-only runtime inventory and retention reasons
	@python3 $(IOS_SCRIPTS)/runtime.py audit "$(IOS_SIM_MIN)" "$(IOS_SIM_CUR)" "$(IOS_SIM)"

.PHONY: ios-prune
ios-prune: ## iOS: free disk from finished work (old worktrees' simulator clones and build output, unavailable simulators); IOS_PRUNE_DRY_RUN=1 only lists
	@$(IOS_SCRIPTS)/prune.sh

.PHONY: ios-script-test
ios-script-test: ## iOS: tests for the shell tooling (xcodebuild watchdog, simulator cap and guards, process-tree stop, prune, TestFlight, device run, D probe summary); no Xcode needed
	@python3 $(IOS_SCRIPTS)/runtime.py check
	@python3 -B $(IOS_SCRIPTS)/tests/runtime_test.py
	@$(IOS_SCRIPTS)/tests/watchdog-test.sh
	@$(IOS_SCRIPTS)/tests/sim-cap-test.sh
	@$(IOS_SCRIPTS)/tests/run-limited-test.sh
	@$(IOS_SCRIPTS)/tests/prune-test.sh
	@$(IOS_SCRIPTS)/tests/testflight-test.sh
	@$(IOS_SCRIPTS)/tests/device-run-test.sh
	@$(IOS_SCRIPTS)/tests/dprobe-summary-test.sh

.PHONY: check-ios
check-ios: ## iOS gate: gen, swift test, Unit + UI + Intents on minimum and current, lint, Xcode version
	@IOS_SIM_MIN_DEFAULTED=$(IOS_TEST_SIM_DEFAULTED) IOS_SIM_CUR_DEFAULTED=$(IOS_CUR_SIM_DEFAULTED) $(IOS_SCRIPTS)/check-ios.sh "$(IOS_SIM_MIN)" "$(IOS_SIM_CUR)"

.PHONY: ios-check-ci
ios-check-ci: ## iOS: what CI runs on a ready PR (gen, build + Unit plan at the deployment floor, no signing)
	@$(IOS_SCRIPTS)/check-ci.sh "$(IOS_SIM_CI)"

.PHONY: ios-sim-run
ios-sim-run: ios-gen ## iOS: build, install and launch on a simulator (IOS_SIM; URL=quickr://... opens it)
	@IOS_SIM_DEFAULTED=$(IOS_SIM_DEFAULTED) $(IOS_SCRIPTS)/sim-run.sh "$(IOS_SIM)" "$(URL)"

IOS_SHOTS ?= docs/ios/demo/m0
.PHONY: ios-shots
ios-shots: ios-gen ## iOS: light + dark screenshots with a clean status bar into IOS_SHOTS
	@$(IOS_SCRIPTS)/shots.sh "$(IOS_SIM)" "$(IOS_SHOTS)"

IOS_GIF ?= docs/ios/demo/m0/launch.gif
.PHONY: ios-demo-record
ios-demo-record: ios-gen ## iOS: record a launch on the simulator and convert to IOS_GIF
	@$(IOS_SCRIPTS)/demo-record.sh "$(IOS_SIM)" "$(IOS_GIF)"

# Integration harness: this worktree's own docker stacks + fault proxy. See ios/README.md.
.PHONY: ios-integration
ios-integration: ## iOS: integration suite vs this worktree's stacks (up, smoke, tests, down)
	@$(IOS_SCRIPTS)/integration.sh

.PHONY: ios-uitest-e2e
ios-uitest-e2e: ios-gen ## iOS: end-to-end UI tests vs this worktree's stack (IOS_SIM; up, test, down)
	@$(IOS_SCRIPTS)/uitest-e2e.sh "$(IOS_SIM)"

.PHONY: ios-device-run
ios-device-run: ios-gen ## iOS: signed Debug build, install and launch on the paired iPhone (IOS_DEVICE; URL=quickr://...)
	@$(IOS_SCRIPTS)/device-run.sh "$(IOS_DEVICE)" "$(URL)"

.PHONY: ios-testflight
ios-testflight: ios-gen ## iOS: archive and upload to TestFlight (ASC API key; see ios/README.md, TestFlight)
	@$(IOS_SCRIPTS)/testflight.sh

.PHONY: ios-testflight-dry-run
ios-testflight-dry-run: ios-gen ## iOS: the TestFlight archive unsigned; no export or upload, no credentials
	@$(IOS_SCRIPTS)/testflight.sh --dry-run

.PHONY: ios-perf-launch
ios-perf-launch: ios-gen ## iOS: debug-build launch timings over the 10k-entry perf store (IOS_SIM; PerfLaunchUITests)
	@IOS_SIM_DEFAULTED=$(IOS_SIM_DEFAULTED) $(IOS_SCRIPTS)/perf-launch.sh "$(IOS_SIM)"

IOS_PERF_CONFIG ?= Release
.PHONY: ios-perf-cold-start
ios-perf-cold-start: ios-gen ## iOS: the < 1 s cold-start target over the perf store (IOS_SIM; IOS_PERF_CONFIG, default Release)
	@IOS_SIM_DEFAULTED=$(IOS_SIM_DEFAULTED) IOS_PERF_CONFIG=$(IOS_PERF_CONFIG) $(IOS_SCRIPTS)/perf-cold-start.sh "$(IOS_SIM)"

.PHONY: ios-integration-up
ios-integration-up: ## iOS: start this worktree's integration stacks (writes ios/build/integration.env)
	@$(IOS_SCRIPTS)/integration-up.sh

.PHONY: ios-integration-down
ios-integration-down: ## iOS: stop this worktree's integration stacks
	@$(IOS_SCRIPTS)/integration-down.sh

.PHONY: ios-sim-clone
ios-sim-clone: ## iOS: boot this worktree's own simulator under the cap (created from IOS_SIM_MIN on first use); print its UDID
	@$(IOS_SCRIPTS)/sim-clone.sh "$(IOS_SIM_MIN)"

.PHONY: ios-clean
ios-clean: ## iOS: remove the generated project and build output
	rm -rf ios/quickR.xcodeproj ios/build ios/QuickrKit/.build ios/QuickrKit/.swiftpm
