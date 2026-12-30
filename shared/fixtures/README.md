# Shared fixtures

Generated from the backend and checked by every platform (the Swift tests in
`ios/QuickrKit` bundle them as resources). **Never edit these by hand.** Run
`make vectors` (it needs the test database, like `make check`) and commit the
result.

| File                           | Generator                                                                                                             | Checked by                                                                                                                                    |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `due-vectors.json`             | `backend/tests/test_due_vectors.py` (real `services/schedule.py`)                                                     | pytest drift check; Swift `QuickrCore` due tests (M1)                                                                                         |
| `quicklog-vectors.json`        | `backend/tests/test_quicklog_vectors.py` (`services/quicklog.py`)                                                     | pytest drift check; `frontend/src/lib/quickLog.vectors.test.ts`; Swift (M1)                                                                   |
| `answer-text-vectors.json`     | `backend/tests/test_answer_text_vectors.py` (`services/answers.py`)                                                   | pytest drift check; `frontend/src/lib/answerText.vectors.test.ts`; Swift `AnswerTextVectorTests`                                              |
| `jsnumber-vectors.json`        | `frontend/scripts/gen-jsnumber-vectors.js` (V8 `String(x)`, run once by hand)                                         | Swift `JSNumberVectorTests`; pytest (`js_number_string` in `services/quicklog.py`)                                                            |
| `notification-vectors.json`    | `backend/tests/test_notification_vectors.py` (`services/notification.py`)                                             | pytest drift check; Swift notification categories (M3, spec test N1)                                                                          |
| `apns-payload-vectors.json`    | `backend/tests/test_apns_payload_vectors.py` (`push/apns.render`)                                                     | pytest drift check; Swift DEBUG demo reminder (`DueReminderVectorTests`, M3 media)                                                            |
| `action-entry-id-vectors.json` | `backend/tests/test_action_entry_id_vectors.py` (`services/notification.py`)                                          | pytest drift check; `frontend/src/lib/pushActions.test.ts`; Swift action handler (M3)                                                         |
| `home-vectors.json`            | `backend/tests/test_home_vectors.py` (`list_topics`, test database)                                                   | pytest drift check; Swift home list ordering, status filter and search (M2)                                                                   |
| `home-due-vectors.json`        | `frontend/src/lib/home.vectors.test.ts` (`dueParts`, `splitByDue`, `dueCount`, vitest)                                | vitest drift check; Swift home due pill, sections and `dueCount` (M2, R11)                                                                    |
| `entries-vectors.json`         | `backend/tests/test_entries_vectors.py` (`list_entries`, test database)                                               | pytest drift check; Swift topic entry list filters, order and sources (M2)                                                                    |
| `entries-range-vectors.json`   | `frontend/src/lib/entries.vectors.test.ts` (`rangeStart`, `parseRange`)                                               | vitest drift check; Swift entries range filter (M2)                                                                                           |
| `stats-vectors.json`           | `backend/tests/test_stats_vectors.py` (the app, via ASGI)                                                             | pytest drift check; input of `stats-chart-vectors.json`; Swift stats decoding and requests (M6)                                               |
| `stats-chart-vectors.json`     | `frontend/src/components/charts/stats.vectors.test.ts` (the PWA's chart code; also reads `timing-stats-vectors.json`) | vitest drift check; Swift chart models and Overview summaries (M6), activity strip, sparklines and lap-type stats (T2 M4)                     |
| `builder-vectors.json`         | `backend/tests/test_builder_vectors.py` (`schemas/questions.py`, `services/compat.py`, `slugify`)                     | pytest drift check; Swift `BuilderVectorTests`                                                                                                |
| `schedule-vectors.json`        | `frontend/src/lib/schedule.vectors.test.ts` (`schedule.ts`, vitest)                                                   | vitest drift check; Swift schedule editor (TOPIC, M2)                                                                                         |
| `builder-ui-vectors.json`      | `frontend/src/lib/builderUi.vectors.test.ts` (`builder.ts`, `questionSummary.ts`, vitest)                             | vitest drift check; Swift builder screens and versions list (BUILDER-UI, M6; timed cases I-MANAGE)                                            |
| `run-fold-vectors.json`        | `backend/tests/test_run_fold_vectors.py` (`services/run_fold.py`)                                                     | pytest drift check; vitest `runFold.vectors.test.ts` (`lib/runs/fold.ts`, F-CORE); Swift `RunFoldVectorTests`                                 |
| `run-cycle-vectors.json`       | `backend/tests/test_run_cycle_vectors.py` (`run_fold.cycles`)                                                         | pytest drift check; the clients' ports of the cycle function (run-epic.md §1.6; streams 2a, 2b)                                               |
| `run-auto-end-vectors.json`    | `backend/tests/test_auto_end.py` (`run_fold.auto_end_at`)                                                             | pytest drift check only: the server alone ends a run (run-epic.md §1.6)                                                                       |
| `timing-stats-vectors.json`    | `backend/tests/test_timing_stats_vectors.py` (`services/timing_stats.py`)                                             | pytest drift check; `getTopicTiming` (T-STATS); vitest `timingStats.vectors.test.ts` (`lib/runs/stats.ts`, F-CORE); Swift timing chart models |
| `duration-format-vectors.json` | `backend/tests/test_duration_vectors.py` (`run_fold.fmt_duration`)                                                    | pytest drift check; vitest `format.vectors.test.ts` (`lib/runs/format.ts` `fmtDuration`, F-CORE); Swift `fmtDuration` (I-CORE)                |
| `live-activity-vectors.json`   | `backend/tests/test_live_activity_vectors.py` (`services/push/live_activity.py`)                                      | pytest drift check; Swift `LiveActivityVectorTests` (I-LA)                                                                                    |
| `entry-summary-vectors.json`   | `backend/tests/test_entry_summary_vectors.py` (`services/summary.py`)                                                 | pytest drift check; vitest `entrySummary.vectors.test.ts` (F4-SUMMARYLINE); Swift `EntrySummaryVectorTests` (I4-SUMMARYLINE)                  |
| `timer-expr-vectors.json`      | `backend/tests/test_timer_expr_vectors.py` (`services/timer_expr.py`)                                                 | pytest drift check; vitest `timerExpr.vectors.test.ts` (F1-BUILDER); Swift `TimerExprVectorTests` (I1-CORE)                                   |
| `appearance-vectors.json`      | `backend/tests/test_appearance_vectors.py` (`services/appearance.py`)                                                 | pytest drift check; vitest `appearance.test.ts`; Swift `TopicThemeTests` (palette, icons, tags)                                               |
| `theme-vectors.json`           | `scripts/gen-themes.py` from `shared/themes.json` (`make themes`, not `make vectors`)                                 | `gen-themes.py --check` (CI `frontend` job); vitest `themes.test.ts`; Swift `ThemeCatalogTests`                                               |
| `api/*.json`                   | `backend/tests/test_api_fixtures.py` (the app, via ASGI)                                                              | pytest drift check; Swift `QuickrData` decoding tests (M1)                                                                                    |

## Drift checks

Each generator rebuilds its output on every `pytest` run. With
`QUICKR_UPDATE_VECTORS=1` (what `make vectors` sets) it writes the files;
otherwise the test fails when a committed file differs ("… is stale - run 'make
vectors'"). So `make check` and CI fail when the logic or the API changes and
the fixtures don't. Review the regenerated diff: it is the behaviour change that
the Swift port has to follow.

## `due-vectors.json`

- `meta`: generator version, the tzdata release used (informational only: not
  compared, because CI and macOS ship different releases; the 2026 rules are the
  same in all of them), `early_window_max_seconds`, `lookback_days`,
  `lookahead_days`, and `semantics`: the rules in prose, including PEP 495
  `fold=0` (a time in a spring-forward gap uses the pre-gap offset, so it lands
  after the gap; an ambiguous time uses its first occurrence).
- `schedules`: `id -> schedule` (the API's JSON shape). Cases refer to them by
  id.
- `slots[]`: `{name, schedule, start, end, expected[]}`: `daily_slots` over
  `[start, end]`.
- `due[]`:
  `{name, schedule, now, last_entry_at, schedule_since, archived, expected: {is_due, due_since, next_due_at, last_entry_at}}`:
  `compute_due`.
- `messages[]`: `{name, timezone, due_since, now, expected}`: `due_message`.
  `%a`/`%b` are C-locale English abbreviations.

Every timestamp is UTC ISO-8601 at second precision with a `Z` suffix. Each case
is one line, so diffs stay readable.

## `quicklog-vectors.json`

- `eligibility[]`: `{name, questions, expected}`. `expected` is `null`,
  `{kind: "chips", key, options: [{value, label}]}` (active options in order) or
  `{kind: "number", key}`.
- `initial[]`: `{name, question, last, expected}`: the text a number quick-log
  starts with. `last` is any JSON value. Numbers print as JS `String(n)` would
  (`7.0` gives `"7"`, `1e21` gives `"1e+21"`).

## `answer-text-vectors.json`

- `meta.python_whitespace`: every code point Python's `str.strip()` removes (it
  differs from JS `trim()`: U+001C–U+001F and U+0085 strip, U+FEFF doesn't).
- `cases[]`: `{name, question, raw, expected}`. Strings are arrays of code
  points. `raw` is what the user typed (one string, or the picked values of a
  multi-select). `expected` is `{ok: true, value}` (what the server stores;
  `null` = unanswered) or `{ok: false, message}` (the clients' message).

## `jsnumber-vectors.json`

- `cases[]`: `{bits, string}`: a double as 16 big-endian hex digits and what JS
  `String(x)` prints for it. 5,000+ cases: edge values, powers of ten, random
  bit patterns and typed-looking decimals, from a seeded generator. Not
  regenerated by `make vectors` (it needs Node, not the backend): rerun
  `node frontend/scripts/gen-jsnumber-vectors.js` only to add cases.

## `notification-vectors.json`

What a reminder offers to log, and its notification category
([docs/ios/specs/notifications.md](../../docs/ios/specs/notifications.md) §2.3,
§4). The iOS app registers categories from its local store, so its port must
produce byte-identical descriptors, actions and category ids.

- `meta.semantics`: the rules in prose (descriptor, `last_value`, actions, hash
  input, category id, body suffix, `fmt`).
- `cases[]`:
  `{name, server_id, topic_id, version, questions, timer, counts, last, expected}`.
  `timer` is the version's timer (`{steps}`) or null; a timed version's
  `quick_log` is `{type: "timed"}` whatever its questions
  ([timers.md](../../docs/specs/timers.md) §10.1). `counts` maps an option value to the number of entries that chose it, and
  `last` is the latest numeric answer for the key (any JSON value). `expected`
  is `{quick_log, actions[], hash_input, category_id, body_suffix}`, with
  `quick_log`, `hash_input` and `category_id` null and `actions` empty when the
  topic isn't quick-loggable. Each action is `{kind, identifier, title}`, plus
  `text_input_button_title` and `text_input_placeholder` for `kind: "input"`.
  `kind` is `log`, `input`, `open` (the "More…" action, identifier `…|m|`), or
  `start` (a timed topic's "Start", identifier `…||t|`).
  `hash_input` is already NFC-normalised, with U+001E and U+001F separators.
- `fmt[]`: `{kind, value, bits, expected}`: how numbers appear in action titles
  and identifiers: the shortest round-trip decimal, positional, never rounded to
  `decimals`. Doubles carry `bits` (IEEE 754, big-endian hex), so a port can
  build the exact value without trusting its JSON parser.

## `apns-payload-vectors.json`

Whole due-reminder payloads, as `apns.render` lays them out over the
scheduler's inputs ([notifications.md](../../docs/ios/specs/notifications.md)
§2). The iOS app's DEBUG demo reminder (`-QuickrDemoNotify`, for the milestone
screenshots) builds the same notification on the simulator, so it must match.

- `cases[]`: `{name, server_id, topic_id, topic_slug, title, body, version,
due_since, questions, timer, counts, last, expected}`. `title` is the topic name,
  `body` the scheduler's message, and `questions`, `timer`, `counts` and `last` feed the
  descriptor as in `notification-vectors.json`. `due_since` may be any ISO 8601
  instant. `expected` is the APNs JSON body: `aps` (alert title and body,
  `category`, `thread-id`, `sound`, `mutable-content`, `relevance-score`) and
  `quickr`.
- `meta.semantics`: the rules in prose (title cut, body suffix, canonical slot).

## `home-vectors.json`

The home list as the server orders, filters and searches it, for the iOS app's
offline port. The real `list_topics` runs against a fixed set of topics in the
test database, at a fixed `meta.now`.

- `meta`: `generator`, `version`, `now` (the instant due state is computed at)
  and `collation`: the test database's `datcollate`, informational only. The
  server runs `postgres:18-alpine`, whose musl `strcoll` compares bytes whatever
  `datcollate` says, so `ORDER BY lower(name)` is the lowercased name's UTF-8
  byte order, without normalisation. The `collation sample` topics pin that down:
  spaces and punctuation (`a b` < `a-c` < `a.b` < `ab`), case ties, accents after
  `z` (`zed` < `é b` < `éclair`) and an NFD `É` among the `e`s.
- `topics[]`: every topic as `GET /topics/{id}` returns it, with `due` computed
  at `meta.now`: active and archived, daily and interval schedules (due, due at
  the same instant, not due until later today, tomorrow or next week, satisfied
  by an entry, `schedule_updated_at` null), unscheduled topics with and without
  entries, an older topic version whose questions no longer count.
- `cases[]`: `{name, status, sort, q, expected}`. `expected` is the full ordered
  list of topic ids `list_topics(q, status, sort, now=meta.now)` returns. `q` is
  a string or `null`.

The rules the cases pin down:

- `status`: `active` or `archived` keeps that status; `all` keeps both.
- `q` is stripped of surrounding whitespace (a blank `q` matches everything) and
  matched as a case-insensitive substring (`ILIKE`, `%` and `_` literal) of the
  name, slug, description, or a current-version question's `key`, `label` or
  `help_text`. Questions only in older versions don't match. There is no accent
  folding (`cafe` doesn't find `Café`); non-ASCII case folding follows the
  database's `LC_CTYPE` (`CAFÉ` finds `Café` under `en_US.utf8`).
- `due`: due topics first, by `due.due_since` ascending; then other scheduled
  topics by `due.next_due_at` ascending (archived ones have none and sort last
  in this group); then unscheduled topics by activity (`last_captured_at`, else
  `updated_at`) descending. Each group breaks ties by id ascending.
- The other sorts order by `lower(name)`, `updated_at`, `created_at` or
  activity, ascending or (leading `-`) descending, then by id ascending, also
  for the descending sorts.

Timestamps are UTC ISO-8601; the server drops a zero fraction, so the topics'
instants have no fraction. Each case is one line.

## `home-due-vectors.json`

The home screen's due pill and sections, which the PWA computes client side
(`dueParts` in `frontend/src/lib/schedule.ts`, `splitByDue` in
`frontend/src/lib/home.ts`). Generated by vitest, not pytest: `make vectors`
runs it with `QUICKR_UPDATE_VECTORS=1`, and the frontend tests are its drift
check. The text is locale and time zone dependent, so the vectors hold the
decision, not the label.

- `meta`: `generator`, `version`, `timezone` (`Europe/London`: the generator
  pins `TZ` to it, and `day_offset` is in it), `fresh_due_ms` (a due slot reads
  "Due now" while younger than this, else "Overdue") and `soon_ms` ("Due in …"
  up to and including this wait).
- `due_view[]`: `{name, now, due, expected}`. `due` is the topic's `due` (or
  `null`). `expected` is `{tone, kind, when?, minutes?}`:
  - `tone`: `none`, `due`, `overdue`, `soon` or `later`.
  - `kind`: `none` (no label), `due_now` ("Due now"), `due_since` ("Due now ·
    since {when}"), `overdue_since` ("Overdue · since {when}"), `due_in` ("Due
    in {minutes} min", or "{round(minutes / 60)} h" from 60), `next` ("Next
    {time}": the slot is later today) or `when` (another day, capitalised:
    "Tomorrow 08:00", "Mon 08:00", "12 Oct").
  - `when`: `{at, day_offset}` for `due_since`, `overdue_since`, `next` and
    `when`. `at` is the instant (`due_since`, or the passed `next_due_at`, or
    the next slot), as given. `day_offset` is the number of local calendar days
    from `now`'s day to `at`'s day:
    `round((midnight(at) - midnight(now)) / 86400000 ms)`, so DST days still
    count as one. `formatWhen` shows 0 as the time, -1 as "yesterday {time}", 1
    as "tomorrow {time}", `|d| < 7` as "{weekday} {time}", else the date.
  - `minutes`: for `due_in`, `max(1, round(wait_ms / 60000))` with JS
    `Math.round` (halves round up).
- `split[]`: `{name, now, topics, open_runs, expected}`. Each topic is
  `{id, status, scheduled, due}`. `open_runs` are the ids of the topics with an
  open run (running or paused; an id may name no listed topic). `expected` is
  `{due, upcoming, other, due_count}`, the ids in order: active topics without
  an open run that are due now (the server says `is_due`, or
  `next_due_at <= now`) in input order; other active scheduled topics, stably
  sorted by `next_due_at` (none counts as `9999-12-31`); everything else
  (including archived topics) in input order. `due_count` is `dueCount`, the
  length of `due` (timers.md §11.1).

Timestamps are UTC ISO-8601, some with milliseconds. Each case is one line.

## `entries-range-vectors.json`

The entries page's date-range filter, which the PWA computes client side
(`rangeStart` in `frontend/src/lib/dates.ts`, sent as `captured_from` by
`filterQuery` in `frontend/src/lib/filters.ts`). Generated by vitest, like
`home-due-vectors.json`.

- `meta`: `generator`, `version`, `timezone` (`Europe/London`: the generator
  pins `TZ` to it, and `expected` is in it).
- `cases[]`: `{name, now, range, expected}`. `range` is `7d`, `30d`, `90d` or
  `all`. `expected` is the exact `captured_from` string: local midnight of
  `now`'s day minus `days - 1` calendar days (so "7 days" is today and the 6
  before), formatted `YYYY-MM-DDTHH:MM:SS±HH:MM` with the offset in force at
  that midnight, which can differ from `now`'s across a DST change. `all` gives
  `null` (no `captured_from` sent). The cases cover both sides of local
  midnight, BST and GMT, the 2026 DST start (29 Mar) and end (25 Oct) days as
  `now` and as the range start, the year boundary and the 2028 leap day.
- `parse[]`: `{raw, expected}`: the `?range=` URL param (`parseRange`). An
  exact preset is kept; anything else (missing, empty, other case, padded,
  unknown) is the default `30d`.

`now` is UTC ISO-8601 with a `Z` suffix, some with milliseconds. Each case is
one line.

## `schedule-vectors.json`

The topic schedule editor's rules, which the PWA runs client side
(`frontend/src/lib/schedule.ts`). Generated by vitest, like
`home-due-vectors.json`, with the server-default limits (`FALLBACK_LIMITS`).

- `meta`: `generator`, `version`, `timezone` (`Europe/London`: a saved schedule
  opens with the device zone for the fields it doesn't set, so the generator
  pins `TZ`) and `limits` (`time_pattern`, `schedule_max_times`,
  `interval_min_minutes`, `interval_max_minutes`).
- `validate[]`: `{name, draft, expected}` (`scheduleFromDraft`). A `draft` is
  `{kind, times, days, timezone, every, unit, notify}` with `times` as plain
  strings. `expected` is `{ok: true, schedule}` (the API body; `null` for no
  schedule) or `{ok: false, issues: [{path, message}]}`, every issue in order,
  `path` relative to the draft (`["times", 1, "value"]`). Zones are limited to
  ones every platform agrees on (canonical IANA names, plainly unknown ones).
- `describe[]`: `{schedule, expected}` (`describeSchedule`).
- `split[]`: `{minutes, every, unit}` (`splitInterval`).
- `from_schedule[]`: `{schedule, expected}` (`draftFromSchedule`; `expected`
  is a draft, as above).
- `field_for[]`: `{path, expected}` (`scheduleFieldFor`): a server error path
  relative to the request body, and the draft field it lands on without the
  `schedule.` prefix (`times.0.value`, `every`…), or `null`.
- `next_time[]`: `{times, expected}` (`nextScheduleTime`, the "+ Time" default).

## `builder-ui-vectors.json`

The builder screens' client-side rules, which only the PWA has
(`frontend/src/lib/builder.ts` and `questionSummary.ts`); what the server
decides about questions is `builder-vectors.json`. Generated by vitest in
en-US (the generator checks the locale).

- `meta`: `generator`, `version`, `locale`.
- `new_question[]`: `{type, expected}` (`newDraftQuestion`). A draft is the
  PWA's `DraftQuestion` without its `uid`s: `{type, key, label, help_text,
required, keyEdited, locked, min, max, unit, decimals, min_length,
max_length, multiline, options: [{value, label, archived, valueEdited,
locked}], multiple, min_selected, max_selected, publishedMultiple}`, every
  constraint as the text of its field.
- `from_question[]`: `{question, locked, expected}` (`draftFromQuestion`: the
  draft a published question opens as in the editor).
- `preview[]`: `{name, index, draft, expected}` (`previewQuestion`: the live
  preview's best-effort question; `index` numbers the placeholders).
- `constraint_text[]`: `{question, expected}` (`constraintText`: the versions
  list's line under each question).

Timed topics (timers.md §2.1). A step draft is `{key, label, locked}` (the
PWA's `DraftStep` without its `uid`); `locked` marks a step of the base
version, whose key never changes.

- `new_step[]`: `{label, taken, history, expected}` (`newDraftStep`: the key
  derived from the label, unique among `taken` and every `history` key; `step`
  when the label has no usable characters; `''` for a blank label). `history`
  is every step key the topic's versions have used, with its latest label
  (`stepHistory`): a label equal, ignoring case and surrounding space, to a
  historic step's whose key isn't in `taken` takes that key back.
- `from_timer[]`: `{timer, expected: {timed, steps, laps, variables}}`
  (`draftFromTimer`: the draft a published timer opens as, every step, lap type
  and alert locked, each variable's ms as its duration text).
- `step_label[]`: `{name, step, label, taken, history, expected}`
  (`withStepLabel`: a locked step keeps its key, a new one re-derives it as
  `new_step` does).
- `timer_output[]`: `{name, draft: {timed, steps, laps, variables}, expected:
{timer, issues}}` (`timerFromDraft`: the normalised timer a publish sends,
  with `at_ms` filled, or every issue at the draft's paths, `["steps", 0,
"key"]`, `["laps", 0, "key"]`, `["steps", 0, "alerts", 1, "at"]`,
  `["variables"]`, with `timer` null). Keys of steps and lap types share one
  namespace; labels may repeat, as on the server. The steps-only cases are the
  v1 builder's.
- `timer_changes[]`: `{name, base, next, expected}` (`timerChanges`: the review
  sheet's timing lines, steps then lap types, variables and alerts). `steps
only: …` cases are v1 timers.

Timer v2 (timers2.md §1.6, §12.1). A step draft gains `alerts`; a lap-type draft
is `{key, label, locked, alerts}`; an alert draft is `{key, label, at, locked}`
(`at` as typed, never trimmed); a variable draft is `{name, duration}` (the
duration as typed, `m:ss` or `h:mm:ss`). A timer history is `{steps, laps}`,
each `[{key, label}]` (`timerHistory`).

- `new_lap_type[]`: `{label, taken, history, expected}` (`newDraftLapType`: as
  `new_step`, with `lap` for a label with no usable characters; `taken` holds the
  draft's other lap types' and steps' keys; it avoids every historic key of both
  kinds, and takes back only a retired lap type's key).
- `lap_type_label[]`: `{name, lap_type, label, taken, history, expected}`
  (`withLapTypeLabel`).
- `variable[]`: `{name, duration, expected: {name, variable, issues}}`: the name as
  entered (lowercased), then `convertDraftVariable`: `{name, ms}` or the issues at
  `["name"]` / `["duration"]`.
- `alert_expr[]`: `{name, at, variables, expected}` (`alertPreview`: `{ms, text}`
  with `text` = `fmtDuration(ms)`, or `{error, pos}` with the server's message as
  the PWA shows it; only valid, first-named variables count).

## `entries-vectors.json`

A topic's entry list as the server filters and orders it, for the iOS app's
offline port. The real `list_entries` (`order="-captured_at"`) runs against one
topic with three versions and 20 entries in the test database.

- `meta`: `generator` and `version`.
- `topic`: the topic as `GET /topics/{id}` returns it.
- `entries[]`: every entry of the topic as `GET /topics/{ref}/entries` returns
  it, in no particular order (not sorted by time or id).
- `cases[]`: `{name, filters, expected}`. `filters` is
  `{captured_from, version, source}`, each `null` when unset; `captured_from` is
  the query string as a client sends it (ISO-8601 with `Z` or an offset such as
  `+02:00` or `-05:00`, one with a fraction). `expected` is the full ordered
  list of entry ids `list_entries` returns.
- `sources[]`: `{value, count}`, `topic_stats(...).sources` without filters.

The rules the cases pin down:

- `captured_from` keeps entries with `captured_at >= captured_from`
  (inclusive), compared as instants: the offset only changes how the instant is
  written. Entries sit exactly on the boundaries and 1 s before them.
- `version` and `source` are exact matches (`source` is case-sensitive: `UI`
  matches nothing). Filters combine with AND.
- Order: `captured_at` descending, then id ascending. Several entries share a
  `captured_at`, with ids neither in insertion order nor descending, so only
  the id tie-break gives `expected`.
- `sources`: by count descending. The server has no tie-break between equal
  counts (the SQL order is undefined there), so the data has no count ties.

Timestamps are UTC ISO-8601 without a fraction. Each case is one line.

## `builder-vectors.json`

What the server decides about the question configs the topic builder produces, so
the iOS builder (`QuickrCore/Builder`) can prove it agrees offline.

- `questions[]`: `{name, drafts, expected: {errors}}`. `drafts` is a question
  list as the builder edits it: every constraint is the text of its field
  (`"1.5"`, `""` = not set), plus `type`, `key`, `label`, `help_text`,
  `required`, `multiline`, `multiple` and `options[{value, label, archived}]`.
  The server sees what a client sends: numbers parsed from the text (a whole
  number below 1e16 as a JSON integer, like Swift's `JSONEncoder`), empty
  help text and unit as null, and selection limits only when `multiple`.
  `errors` lists the sorted dotted locations, relative to the list, where
  `QuestionSet` rejects it (`""` is the list itself, `0.max`,
  `1.options.0.label`); `[]` means accepted. Cases cover every rule, the
  limits' edges, code-point lengths, `casefold` label duplicates (`Straße` /
  `STRASSE`) and which whitespace pydantic strips (Unicode `White_Space`: not
  U+001C–U+001F or U+FEFF, unlike Python's `str.strip()` and JS `trim()`).
- `compat[]`: `{name, history, proposed, expected}`. `history` is a list of
  versions, oldest first, and every question is the API's full shape.
  `expected` is `check_compatibility`'s report. Python visits option sets in
  hash order, so `issues` are sorted by `(level, question_key, message)` and
  each change's `details` are sorted; compare them sorted.
- `timers[]`: `{name, timer, expected: {errors, timer}}` (generator version 4,
  timers2.md §1.3). `timer` is a version's timer as a client sends it: v2
  `{steps, laps, variables}` with alerts on steps and lap types, or the v1
  shape `{steps: [{key, label}]}` (no steps is a plain stopwatch). `errors`
  lists the sorted dotted locations, relative to the timer, where `Timer`
  rejects it (`steps`, `steps.2.key`, `laps.0.key`, `variables.1.ms`,
  `laps.0.alerts.0.at`); `[]` means accepted. `expected.timer` is the
  normalised timer the server stores when accepted (every list present, labels
  stripped, variable names lowercase, `at_ms` evaluated, a sent `at_ms`
  ignored), else null. Keys of steps and lap types follow the question key rule
  and share one namespace; step labels follow the question label limit and need
  not be unique; lap-type and alert labels are at most 64; at most 30 steps, 8
  lap types, 16 variables and 8 alerts per step or lap type.
- `slugs[]`: `{input, expected}`: `slugify` (`services/topics.py`), which gives
  `topic` when nothing is left.
- `casefold[]`: `[code point, [folded code points]]` for every code point whose
  Python `str.casefold()` isn't itself (`meta.unicode_version` is Python's).
  The server compares labels by `casefold()`, code point by code point, with no
  normalisation: "é" and "e\u0301" are different labels, KELVIN SIGN and "k"
  the same. Foundation's folding and Swift's lowercase mappings disagree with
  it on hundreds of code points, so `ios/scripts/gen-casefold.py` turns this
  list into `QuickrCore/Builder/CaseFoldTable.swift`. `make vectors` writes
  both; the pytest drift check fails when either is stale (or run the script
  with `--check`), and `BuilderVectorTests.casefoldIsPythons` checks the Swift
  table against the fixture for every code point. The generator and the drift
  check refuse a Python whose `unicodedata.unidata_version` isn't the
  fixture's; the backend pins Python 3.14 (`requires-python`, the Dockerfile
  base) so the server's Unicode can't move silently.

## `api/*.json`

There is one file per recorded call, named `<operationId>[.<variant>].json`:

```json
{
  "operation_id": "createEntry",
  "request": { "method": "POST", "path": "/api/v1/…", "body": {} },
  "status": 201,
  "body": {}
}
```

They cover every operation in `openapi.json` except `exportEntriesCsv` (a CSV
download, not JSON). `test_every_operation_has_a_fixture` enforces this: an
operation without a fixture fails unless it is in `UNCOVERED_OPERATIONS`, with
its reason. They also cover every question type (including multi-select enums
and `enum_list` answers), daily and interval due state, a feed entry deletion
and topic deletion, and problem bodies: 422 `invalid_answers` (with `loc`), 422
`invalid_request`, 404, and 409 `conflict` (including deleting an unarchived
topic), `topic_archived` and id conflict. A 204 has `"body": null`. Push
delivery is mocked (every send succeeds), so `sendTestPush` is deterministic.

Only the Python clock used for due computation is frozen, at
`2026-03-04T12:00:00.5Z`, and schedules are backdated to `2026-01-01T00:00:00Z`.
So `due_since` and `next_due_at` are real server output. Every recorded entry
sends a fixed `captured_at`; a defaulted one would come from the database clock.

What can't be frozen is normalised, but only at known response paths: topics,
entries, versions and push subscriptions, the records wrapped in `/changes`
items, and `/changes` deletions. It is never applied inside `meta` or answers.
The generator first checks that the original is a timezone-aware ISO-8601
datetime and fails otherwise:

- The Postgres `now()` fields `created_at`, `updated_at`, `schedule_updated_at`,
  `archived_at`, `deleted_at` and the feed's `server_time` become
  `2026-06-01T12:00:00.123456Z`, unless they hold one of the pinned instants
  above.
- Server-generated UUIDs become `00000000-0000-4000-8000-<n>`, numbered in order
  of first appearance. This includes the feed's `epoch` and `server_id`.
  Client-supplied entry ids are kept. Feed `seq`, `head` and `next` are real:
  the test database restarts its sequences.
- The VAPID public key is replaced with a fixed one, after checking its format.

Every other `*_at`, `due_since` and `start` value in a response body is
format-checked too. The server sends microseconds and drops the fraction when it
is zero. The fixtures contain both forms (for example the normalised `.123456`
timestamps, and `captured_at` and the due instants without a fraction), so
decoders must accept both.

To add an endpoint, add one `rec(...)` call to `scenario()`.

## `action-entry-id-vectors.json`

- `cases[]`: `{name, server_id, topic_id, due_since, expected}`: the id every
  client gives the entry a reminder action logs (notifications.md §7.4), and the
  run id a timed reminder's Start uses (timers.md §10.2).
- `meta.semantics`: the exact bytes hashed. Both ids are lowercased;
  `due_since` is used exactly as the payload carries it, so the non-canonical
  cases give different ids on purpose.

## `stats-vectors.json`

- `meta`: generator version, the pinned `topic_ids`, and `semantics`.
- `cases[]`: `{name, kind: "stats" | "series", topic, question?, query, response}`. `query` is the
  request's query parameters (stats: the entry filters; series: `bucket`, `tz` and the filters);
  `response` is the body the app returned. Series buckets are the server's: `date_trunc` in `tz`
  (weeks start on Monday), `start` the UTC instant of the bucket's local start, and buckets
  without answers left out. The data covers Europe/London's DST days, America/Santiago's
  midnight gap and repeated hour, Asia/Kolkata, a new year, empty, single-entry and 400-day
  topics, and every question kind.

## `stats-chart-vectors.json`

What the PWA's Overview makes of each `stats-vectors.json` case (same `name`), en-US:

- `series[]`: `chart` is `line` (int, double), `stacked` (enum) or `none` (str). `kept` indexes
  the response's points that are drawn; `labelled` indexes `kept` per chart width
  (`meta.widths`); `labels.short`/`labels.long` are the bucket labels in the case's `tz`. Line
  charts add `ticks`, `tick_labels` and `tooltips`; stacked bars add `options`, `max`,
  `totals`, `legend` (`[value, label]`) and `segments` (`[value, count]`, bottom up).
- `stats[]`: the summary (`entries`, `first` in `meta.summary_tz`, `sources`) and each question's
  card: numeric (`mean`, `rows` = median, min, max, std dev, sum, `histogram`), enum
  (`visible`, `top`, `shares`, `colors`) or str (`distinct`, `most_common`, `recent`).
- `default_bucket`, `ticks` (`niceTicks` and `formatTick`), `numbers` (`formatNumber`; NaN and
  null as strings), `percents` (`formatPercent`) and `pick` (`pickLabels`): the helpers alone.

Generator version 2 adds three sections (content-display.md §4.2, §4.3); the models are in
`frontend/src/components/charts/timingModels.ts`:

- `activity[]`: the Overview's activity strip, `activityStrip(captured_at, today, tz)`. Input:
  `tz` (IANA), `today` (the local date in `tz`, `YYYY-MM-DD`) and `captured_at` (epoch
  milliseconds, integers). Expected: `first_day`, the Monday 11 weeks before `today`'s week's
  Monday (calendar arithmetic on dates, never `now − 84 days`); `from`, the `listEntries`
  `captured_from` bound: the first instant of `first_day` in `tz`, as UTC with `Z`; `cells`,
  one `[day, count, level]` per local day from `first_day` to `today` inclusive (78 cells when
  `today` is a Monday, 84 on a Sunday; the grid's slots after today are blank and not listed),
  where an entry counts in the day of its `captured_at` in `tz` and `level` is the intensity
  step (0, 1, 2–3, 4+ → 0–3); `max`, the largest count; `total`, the entries that fell in a
  cell (entries outside the grid are dropped). Cases: empty, the grid's edges, one instant
  (2026-10-25 23:30 UTC) that is 2026-10-26 in `Pacific/Auckland` and 2026-10-25 in
  `America/Los_Angeles` (the day before Auckland's), a `Europe/London` spring-forward and
  fall-back week, `today` on a Monday and on a Sunday.
- `sparklines[]`: a numeric card's sparkline, `sparkline(points, width)`, `H` = 48 px high with
  an inset `P` = 4 px (`SPARK_LAYOUT`). A case named like a `stats-vectors.json` int/double
  series case uses that response's `points` at `meta.spark_width`; the synthetic ones carry
  `points`. Only the points with a non-null `mean` are drawn (call them `d[0..n-1]`, in
  response order); `empty: true` when there are none. Otherwise, with `t` a point's `start` in
  epoch ms, `lo`/`hi` the smallest/largest mean of `d`:
  - `x = P + (t - t(d[0])) / (t(d[n-1]) - t(d[0])) * (width - 2P)`, or `width - P` when
    `t(d[0]) = t(d[n-1])` (one point). Elapsed time, not equal spacing, and not the requested
    range: the first drawn point is at `P`, the last at `width - P`.
  - `y = P + (hi - mean) / (hi - lo) * (H - 2P)` (y grows downward: `hi` at `P`, `lo` at
    `H - P`), or `H / 2` when `hi = lo`.
  - `path` is `[x, y]` per drawn point, each rounded half up to 0.01 (`Math.round(v * 100) /
100`); `last` is `{x, y, value}` of `d[n-1]` (the rounded coordinates and the unrounded
    mean), the marked point; `min` = `lo` and `max` = `hi`, the end labels.
- `timing_models[]`: `stepsByBucket(series, bucket)` for the `timing-stats-vectors.json` case of
  the same `name` (its `expected.series`), bucketed in `tz`: `steps_by_bucket` is `SeriesPoint[]`
  with `option_counts` keyed by step key (the floored mean per run, a run without the step
  counting 0) and `start` the bucket's local start with its offset.

Generator version 3 adds the lap-type stats (content-display.md §4.1; models in
`timingModels.ts`, cards in `src/components/runs/TimingOverview.tsx`):

- `timing_models[]` gains `lap_types_by_bucket`: `lapTypesByBucket(series, bucket)`, the same
  rule as `steps_by_bucket` over each run's `series[].lap_types` instead of its `steps`. Per
  bucket (runs grouped by the bucket of their `captured_at` in `tz`, oldest first): `count` =
  the runs in the bucket; `option_counts[k]` = `floor(sum of lap_types[k] over the bucket's
runs / count)` for every lap-type key `k` any of those runs has, a run without `k` counting
  0; `mean`, `min`, `max` null. A bucket whose runs have no typed laps is still listed, with
  `option_counts` `{}`. Lap-type keys and step keys are separate: a lap type `run` never reads
  a step `run`'s time (case `lap_types_in_series`), nor the other way round. Untyped laps are
  in neither.
- `lap_types[]`: the Overview's lap-type section for the `timing-stats-vectors.json` cases that
  have `expected.lap_types`, plus `laps` (untyped laps only), by `name`, bucketed in `tz`:
  - `cards`: one per `expected.lap_types` row, in that order (the server's: the current
    version's types first): `key`, `label`, `laps` (`plural(laps, 'lap')`: "1 lap", "4
    laps"), `median`, `best`, `mean` (`fmtDuration` of `median_ms`, `best_ms`, `mean_ms`,
    or "—" when null) and `color` (`optionColors` over the lap-type keys in card order: the
    `n`th key gets `var(--color-series-n)` for `n ≤ 6`, then `var(--color-line-strong)`). The median
    is the big figure. `cards` empty (`laps`) means no lap-type section: the v1 "Runs with
    laps" and "Lap time (median)" tiles show instead; with cards those two tiles are hidden
    and the pause tiles stay.
  - `charts`: the stacked "Time per lap type, per {bucket}" chart under the cards, one per
    bucket (`day`, `week`, `month`): `stackedModel(lapTypesByBucket(series, bucket), options)`
    with the lap types (`key`, `label`, card order) as the options. `empty: true` when there
    are no cards (no chart is drawn). Otherwise every bucket of `lap_types_by_bucket` is drawn
    (each has at least one run, so none is dropped), in order, and: `max` = the largest bar
    total, at least 1; `totals` = each bar's sum of `option_counts` (0 for a bucket without
    typed laps: an empty bar); `legend` = `[key, label]` of the lap types some bar has, in
    card order, then keys with no card (none in these cases) as `[key, key]`; `segments` =
    per bar, `[key, ms]` bottom up in legend order, zeros left out; `labelled` per chart
    width `W` (`meta.widths`) as for a stacked `series[]` chart: with `n` bars, gap `g` = 3
    (`BARS_LAYOUT`), bar width `bw = min(36, (W - g(n-1)) / n)` and `offset = (W - (bw·n +
g(n-1))) / 2`, bar `i`'s label centre is `offset + i(bw + g) + bw/2`, and `pickLabels(xs,
52)` keeps, from the last bar backwards, each bar whose centre is at least 52 px left of
    the last kept one (the last bar is always kept; the `pick[]` cases pin this rule);
    `labels.short` / `labels.long` = `formatBucket(start)` in `tz`.
    Values are milliseconds; the tooltip shows them with `fmtDuration`.

## `run-fold-vectors.json`

The run fold ([docs/specs/timers.md](../../docs/specs/timers.md) §4) and the
timing projection (§2.3), as changed by fold v4
([timers2.md](../../docs/specs/timers2.md) §3: lap types, `reopen`, `remove`;
its §3.4 pseudocode is normative) and fold v5
([lap-move.md](../../docs/specs/lap-move.md) §3.3: `move`, pause provenance
`start_id`/`end_id`). Every client folds a run's events with its
own port and must reach the same state, effects and timing. Generator version
6; the case lists are timers2.md §12.1 and lap-move.md §5.1, read from the
specs by the generator's coverage tests, and run-epic.md §1.10.

Fold v6 ([run-epic.md](../../docs/specs/run-epic.md) §1.2 to §1.6: a lap that
names its type, `mark`, `exclude`, a `move` of the start, the stop or a mark,
the automatic stop, `reopen` with `gap: "active"`, `last_activity_at`) has its
own list, **`cases_v6[]`**, in the same shape: `cases[]` gives the same output
under fold v5 and v6, so a client still on v5 runs `cases[]` and a v6 port runs
both. In `cases_v6` an event also carries `lap_type`, `label`, `kind`,
`excluded`, `gap` and `auto`, each **only when set** (absent means null, or
false for `auto`). Two v5 cases, `move-start-no-target` and
`move-stop-no-target`, are gone: v6 makes the start and the stop targets
(`move_start_*`, `move_stop*`).

- `meta`: `run_id` (every case's run), `max_run_ms` (7 days) and `semantics`:
  the rules in prose.
- `timer_sets`: `id -> {steps: [{key, label}], laps: [{key, label}]}`, what the
  fold reads of the run version's timer (timers2.md §3.1). Cases refer to them
  by id.
- `cases[]`: `{name, timer, events, frozen, expected}`. `events` are
  `{id, type, at, seg, step, pause_id, target, to}` in server arrival order
  (`target` names the stop a `reopen` reopens, the event a `remove` removes or
  the boundary a `move` retimes; `to` is a `move`'s new instant, else `null`). `frozen` is
  `null` or `{after, reason}`: events from arrival index `after` on are void
  with `reason` (`run_edited`, `entry_deleted` or `already_closed`) and not
  folded, as the server does once a run is edited, its entry deleted or the run
  discarded. `expected` is `{state, timing}`: `state` is `RunState` (§4.3) plus
  `started_at` and `ended_at`; `effects` maps each lowercase event id to
  `{effect, reason}` (`finish` events have none: the server decides them).
  `timing` is the entry's `Timing` for a stopped run, else `null`. v4 adds
  `terminal_id`, `next_lap_type` and `lap_count` to the state, `lap_type`,
  `event_id` and `opened_by` to segments (`lap_type` to `open`), `id` to
  pauses and `terminal_id` to the timing (timers2.md §3.3).
- `timings[]`: `{name, stored, expected}`: a stored entry timing as every client
  decodes it; a pre-v2 timing's ids and lap types read `null`
  (`timing-pre-v2-null-ids`).

Input `at` values are wire strings, some with sub-millisecond digits or a
non-UTC offset: parse each to integer epoch milliseconds, truncating, and do
all arithmetic on integers. Output instants are UTC with `Z`, with six fraction
digits only when the millisecond part isn't zero (the API's form). Each case is
one line.

Notes for the ports:

- An open pause covers a closed segment up to that segment's end. Measure it to
  the segment's end; don't stand in a large number for "not resumed" (`2**62`
  is past JavaScript's `Number.MAX_SAFE_INTEGER`).
- Time order is `(at, rank, lowercase id)`: a reopened stop's gap pause ranks 0,
  user events 1 and a reopen's gap resume 2. Among user events a resume with the
  same `at` as the pause it names sorts right after that pause
  (`resume-at-the-pause-instant`).

## `timing-stats-vectors.json`

Timing stats ([timers.md](../../docs/specs/timers.md) §9.1, with lap types per
[timers2.md](../../docs/specs/timers2.md) §7.4): what `getTopicTiming` answers
for a set of entries, and what the clients' timing chart models are checked
against. Generator version 3.

- `cases[]`: `{name, versions, current_version, entries, expected}`. `versions`
  maps a version number (a string) to its timer (`{steps, laps}`), or `null`
  for an untimed version. `entries` are `{entry_id, captured_at, timing}`, with `timing` in
  the `run-fold-vectors.json` form or `null` for an untimed entry. `expected`
  is `TopicTiming` (§9.2): `runs`, `complete_runs`, `total`, `steps`,
  `lap_types`, `laps`, `paused` and `series` (each point with `steps` and
  `lap_types`), in integer milliseconds.
- `meta.semantics`: the rules in prose: complete runs only for `total`; floored
  medians and means; which step and lap-type keys are listed, in which order,
  with which label; step and lap-type buckets are keyed separately.

## `duration-format-vectors.json`

- `cases[]`: `{name, ms, expected}`: `fmtDuration(ms)`
  ([timers.md](../../docs/specs/timers.md) §11.1): `m:ss` below one hour,
  `h:mm:ss` from it, truncated to whole seconds, negative as `0:00`.

## `live-activity-vectors.json`

- `timer_sets`: the normalised `Timer` v2 each case's run is pinned to: the run-fold vectors'
  sets ([timers2.md](../../docs/specs/timers2.md) §3.1) with alerts and variables on top (the fold
  ignores them; `alert_at` reads them), plus `long`, `budget` and `escapes` for the byte budget.
- `cases[]`: `{name, event, timer, topic_name, run, payload, bytes, budget?}`: the exact APNs body
  the server sends at `meta.timestamp` for a run whose events are folded as in
  `run-fold-vectors.json` ([timers.md](../../docs/specs/timers.md) §10.3, §10.4; timers2.md §8).
  `run` is that run: its `events` (in `run-fold-vectors.json`'s event shape), the server's
  `status` when it isn't the fold's (`finishing`), and its `revision`; the app builds the same
  content state from it, over `timer_sets[timer]` at `meta.timestamp`, for its local updates.
  `payload.aps["content-state"]` is `RunActivityState`; a `start`'s `attributes` are
  `RunActivityAttributes` (from `topic_name`). `bytes` is the encoded size (at most
  `meta.max_bytes`). `meta.headers` are the request headers, and `meta.apple` the documentation
  every `aps` key was checked against.
- `budget` (the byte budget, timers2.md §8.2): `{limit, steps}`, the limit the body was fitted
  to and the truncation steps that fired, in `meta.budget.steps` order (each label truncated to
  `meta.budget.label_length` characters, then `terminal`). With the 64-character caps no M1 body
  reaches 4 096 bytes, so the two budget cases use a lower `limit` to pin the order; the app
  applies `steps` to the state it builds before comparing. `meta.budget.fixed_bound` is the
  computed worst case after the terminal step.

## `entry-summary-vectors.json`

- `meta`: `max_length` (80), `separator` (`" · "`) and `semantics`, the prose of
  [content-display.md](../../docs/specs/content-display.md) §1.2.
- `question_sets`: name → the entry's version's questions (API shape, in order);
  `timer_sets`: name → the topic's current `Timer`, or `null` for an untimed
  topic. `tiktok` (lap types `run`, `rest`) and `renamed` (`cig`) declare M1's
  lap types; a typed lap segment carries its `lap_type` (timers2.md §3.2).
- `cases[]`: `{name, questions, timer, answers, timing, expected}`: `questions`
  and `timer` name a set; `answers` are wire `AnswerOut` objects, `timing` a wire
  `Timing` or `null`; `expected` is
  `entrySummary(answers, timing, questions, timer)`. Lengths are extended
  grapheme clusters: more than 80 keeps the first 79 and appends `…`, never
  inside a flag, keycap, ZWJ sequence or base-plus-combining-mark (the
  `long_truncation_*` cases). Strings are not Unicode-normalised, so decode them
  as they are. `""` means the entry has nothing to say and the caller shows its
  fallback.

## `timer-expr-vectors.json`

- `meta`: `generator`, `generator_version`, `max_ms` (7 days), `max_length` (64), and
  `semantics`: the grammar, types, error positions and precedence in prose
  ([timers2.md](../../docs/specs/timers2.md) §2).
- `cases[]`: `{name, expr, variables, expected}`. `variables` maps lowercase names to ms.
  `expected` is `{ms}` (whole ms, truncated toward zero) or `{error, pos}`, `pos` a 0-based
  offset in Unicode code points (not UTF-16 units, not grapheme clusters: count
  `unicodeScalars` in Swift and code points in TypeScript). The list holds every case of
  §2.5 plus the edges §2 leaves open (error precedence, the bound on a negative duration,
  sub-ms checks, which whitespace and letters count).

## `theme-vectors.json`

- `meta`: `default` (the default theme's id), `retired` (a removed id → its replacement) and
  `tokens` (the 12 theme tokens, in `index.css` order).
- `themes[]`: in picker order, `id`, `name`, `blurb`, and `light` and `dark` maps of all 12
  tokens, with the derived ones (`sunken`, `ink-soft`, `line-strong`) resolved
  (docs/specs/themes.md §2.2). Edit `shared/themes.json`, never this file.

## `appearance-vectors.json`

- `palette[]`: the twelve colour names in palette order with their light and dark `tint`,
  `tint_soft` and `on_tint`; every `on_tint` on its `tint` is at least `meta.min_contrast`.
- `icons[]`: `value` in, `expected` `{ok, value}` (the stored emoji) or `{ok: false, message}`
  out. `note` says where a platform's predicate needs care (docs/specs/appearance.md §2).
- `tags[]`: `input` in, `expected` `{ok, value}` or `{ok: false, loc, message}`; `loc` is
  `tags.{i}` for a tag or `tags` for the count.
- `reminder_titles[]`: the due reminder's title for `topic_name` and `icon`, cut to
  `meta.max_title_length`.

## `provisioning/`

`embedded.mobileprovision` stand-ins for iOS's APNs environment parser (notifications.md §9.1,
N11): an XML plist inside bytes shaped like a CMS envelope, one file per case (`development`,
`production`, an unknown `staging`, a non-string value, no `aps-environment`, no
`Entitlements`, no `</plist>`, an unparsable plist, garbage). Hand-made, never signed: the Team
ID is `FIXTURE00`.
