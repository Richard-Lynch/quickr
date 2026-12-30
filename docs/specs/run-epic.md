# Spec: the run epic, PR 2 (typed laps, markers, bad data, bowls, targets, the timeline, the hold pad)

**Status:** draft for build, 2026-12-30. iOS and server. The PWA follows (M8), on the wire defined here.

**Epic:** https://github.com/Richard-Lynch/quickr/issues/433. Each item's issue is in the Scope table.

**Reads with:** the epic draft (`docs/feedback-epic-draft.md` on the `worktree-feedback-improvements` branch; the
owner's decisions are its section 6), [timers.md](timers.md), [timers2.md](timers2.md) (fold v4),
[lap-move.md](lap-move.md) (fold v5, `move`, api_level 3), [active-surfaces.md](active-surfaces.md) §2.1,
[client-versions.md](client-versions.md) and the `client-versions` skill.

**Branching:** lap-move Phase B (https://github.com/Richard-Lynch/quickr/pull/343,
https://github.com/Richard-Lynch/quickr/pull/344) is merged onto the integration branch `feat/run-epic`. Every stream
in §4 lands there as a sub-PR. `feat/run-epic` goes to `main` as one PR.

## Scope

| ID   | Item                                                            | Issue                                              | Where in this spec |
| ---- | --------------------------------------------------------------- | -------------------------------------------------- | ------------------ |
| M6-3 | A lap can name its type                                         | https://github.com/Richard-Lynch/quickr/issues/457 | §1.2               |
| M4-2 | Time markers                                                    | https://github.com/Richard-Lynch/quickr/issues/452 | §1.3, §2.4         |
| M5-1 | Bad-data flag per entry and per lap                             | https://github.com/Richard-Lynch/quickr/issues/453 | §1.4, §2.8         |
| M4-1 | Drag any boundary, start and end included                       | https://github.com/Richard-Lynch/quickr/issues/451 | §1.5, §2.3         |
| M6-1 | Cycles and bowls, auto-end, "same bowl or new bowl"             | https://github.com/Richard-Lynch/quickr/issues/455 | §1.6, §2.7         |
| M6-2 | Targets on the timer, counted per bowl                          | https://github.com/Richard-Lynch/quickr/issues/456 | §1.7, §2.7         |
| M3-1 | Timeline bar, one shared component                              | https://github.com/Richard-Lynch/quickr/issues/448 | §2.2               |
| M3-3 | Run screen rebuilt around the timeline                          | https://github.com/Richard-Lynch/quickr/issues/450 | §2.1               |
| M1-3 | The lap's state, unmistakable                                   | https://github.com/Richard-Lynch/quickr/issues/439 | §2.5               |
| M1-5 | Home: search stays near the top                                 | https://github.com/Richard-Lynch/quickr/issues/441 | §2.6               |
| M1-6 | Swipe to remove a lap row                                       | https://github.com/Richard-Lynch/quickr/issues/442 | §2.6               |
| M2-1 | Measure tap-to-pixel delay                                      | https://github.com/Richard-Lynch/quickr/issues/444 | §3.1               |
| M2-2 | Optimistic taps                                                 | https://github.com/Richard-Lynch/quickr/issues/445 | §3.2               |
| M2-3 | Live Activity updates locally                                   | https://github.com/Richard-Lynch/quickr/issues/446 | §3.3               |
| M2-4 | Ease the clock after a correction                               | https://github.com/Richard-Lynch/quickr/issues/447 | §3.4               |
| M7-3 | Hold pad shipped as an input mode                               | https://github.com/Richard-Lynch/quickr/issues/459 | §2.9               |
| M7-2 | Rhythm view, a small prototype                                  | https://github.com/Richard-Lynch/quickr/issues/460 | §2.10              |
| M5-2 | Overview: runs per day, week, month; duration trend with spread | https://github.com/Richard-Lynch/quickr/issues/454 | §2.11              |

Owner notes of 2026-12-29 that this spec also designs for:

| Note | What it asks                                                                                                                                    | Where            |
| ---- | ----------------------------------------------------------------------------------------------------------------------------------------------- | ---------------- |
| F18  | Edit lap rows live: drop a "fake lap" from a mis-click, mend one lap split over two, delete a lap and give its time to a neighbour, move points | §2.6, §2.3       |
| F19  | The pad as a huge circle that shrinks around the press; the distance to a stage swap sized by speed, in any direction                           | §2.9             |
| F20  | The cycle count very visible, designed into the layout                                                                                          | §2.5, §2.1, §2.2 |

Out of scope: every PWA screen (M8); the in-app feedback button (F21,
https://github.com/Richard-Lynch/quickr/issues/465). The PWA's fold, types and decoders are **in** scope, because the
PWA must read the new data correctly from the day the level rises (§1.9).

The topic that matters is **Smoke**, with lap types Inhale, Hold, Exhale, Rest and no alerts. A **cycle** (the
owner's "super-lap") is one Inhale → Hold → (Exhale) → Rest round. The target is about 2:00 of total Inhale per bowl.

## 1. Wire and data: one bump, api_level 3 → 4

### 1.1 Summary

One level bump carries everything. `shared/api-level.json` becomes `api_level 4`, `min_client_level.ios = .web = 4`.
The fold becomes **v6**.

```
RunEventType   += "mark", "exclude"
RunEventIn     += lap_type: QuestionKey | null     // lap only (optional): the type this lap opens
                  label:    ShortLabel | null      // mark only (optional)
                  kind:     string | null          // mark only (optional); "mark" when absent. See §1.3
                  excluded: bool | null            // exclude only (required)
                  gap:      "pause" | "active" | null   // reopen only (optional; "pause" when absent), §1.6
RunEventOut    += the same five fields, echoed; null for other types
                  auto:     bool | null            // stop only, set by the server alone: an automatic end, §1.6
move.target    += the run's start event, the current terminal stop, a mark   // §1.5
TimingSegment  += excluded: bool                   // default false
RunOpenSegment += excluded: bool                   // default false
                  event_id: UUID | null           // its opener, as TimingSegment.event_id (null: the start)
                  opened_by: ... | null           // as TimingSegment.opened_by
Timing         += marks: [TimingMark]              // default []
                  auto_ended: bool                // default false: the terminal stop is an automatic one, §1.6
RunState       += marks: [TimingMark]
                  last_activity_at: datetime      // the latest instant something happened in the run, §1.6
TimingMark      = { id: UUID, at: datetime, label: string | null, kind: string }
TimingEditSegment += lap_type: QuestionKey | null, excluded: bool   // both optional, §1.2, §1.4
EntryOut       += excluded: bool                   // default false
EntryCreate, EntryUpdate += excluded: bool | null  // optional
EntryFilters   += excluded: bool | null            // null: both
LapType        += target_ms: int | null            // §1.7
Timer          += auto_end_ms: int | null, run_noun: ShortLabel | null   // §1.6
TimingSeriesPoint  += excluded: bool, counted_ms: int, cycles: int
TimingLapTypeStats += target_ms: int | null, runs_met: int
TopicTiming    += excluded_runs: int
```

Storage, one Alembic migration on lap-move's head:

| Table        | Column                                    | Notes                   |
| ------------ | ----------------------------------------- | ----------------------- |
| `run_events` | `lap_type text NULL`                      | lap only                |
| `run_events` | `label text NULL`                         | mark only               |
| `run_events` | `kind text NULL`                          | mark only               |
| `run_events` | `excluded boolean NULL`                   | exclude only            |
| `run_events` | `gap text NULL`                           | reopen only             |
| `run_events` | `auto boolean NULL`                       | stop only               |
| `entries`    | `excluded boolean NOT NULL DEFAULT false` | indexed with `topic_id` |

Nothing stored is rewritten. A stored timing without `excluded` or `marks` reads as `false` and `[]`. A stored event
without `lap_type` rotates as today. `_replay` compares the new request fields too, so a reused event id with a different
value is 409 `event_conflict`. `_REQUIRED_FOR["exclude"] = ("target", "excluded")`. A new field on a type that doesn't
take it is 422.

### 1.2 A lap names its type (M6-3)

**Shape.** `lap` gains optional `lap_type`: a key of the lap types of the run's topic version. The server answers 422
for a key that version doesn't have. `start` doesn't take it: a start opens the first lap type, as today.

**Fold rule (replaces `lap_typing` by ordinal).** Walk the final lap segments in time order:

0. A timer with **no lap types** is unchanged: every lap has no type and the label "Lap n", and a `lap_type` sent
   for it is 422 at the server and ignored by the fold. The rules below apply only with one or more lap types. After
   steps, the first lap is "the first lap" of rule 2, as today.
1. A lap whose opener carries a `lap_type` that is one of the timer's keys has that type. An unknown key is treated as
   absent (the pure fold never fails).
2. A lap without one takes the type **after the previous lap's type** in the timer's order, wrapping. The first lap
   takes the first type.
3. The label is `"{type label} {k}"`, where `k` counts the laps of that type so far in the run.
4. `next_lap_type` is the type after the open lap's type.

For a run where no lap names a type, rules 2 and 3 give exactly today's types and labels (each type appears once per
rotation, so `k` is the rotation number). A vector pins that.

**Remove.** A removed lap merges into the one before it, as today. Named laps after it keep their names. Unnamed laps
after it re-derive by rule 2. So removing a lap no longer renames every later lap when the later laps are named.

**Edit times.** An edit rebuilds the timing from `TimingEditSegment`s, which would drop names. So `TimingEditSegment`
gains optional `lap_type`. A level-4 client sends the shown type for every lap segment. `make_timing` applies rules 1
to 3 with it.

**Every existing editor must round-trip it.** The Edit-times drafts and serialisers on iOS
(`QuickrCore/Runs/TimingEdit.swift`) and on the PWA (`frontend/src/components/runs/timingEdit.ts`) drop fields they
don't know today. Both are changed in this PR to carry `lap_type` and `excluded` (§1.4) from the loaded timing into
the saved one, for every segment the edit keeps; a segment the edit adds has neither. Without this, saving times on
a typed or flagged run would rename its laps and clear its flags. Round-trip tests are in stream 2 (§4.3).

**What it buys.** The hold pad sends one `lap` per stage it reaches. A skipped stage sends nothing and records nothing.

| Who                                | Behaviour                                                                                                                       |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| Old client (level ≤ 3), new server | 426 `client_outdated`. Its queue is held; nothing is lost.                                                                      |
| New client, old server             | The old server's strict models answer 422 for `lap_type`. So the client **holds** the item: §1.9.                               |
| Stats                              | No change in shape. A lap's stored `lap_type` is now what the user did, so zero-length filler laps stop appearing.              |
| MCP                                | `run_action` lap takes optional `lap_type`. The instructions gain: "a lap may name its lap type; without one the types rotate". |
| PWA later                          | Send `lap_type` from its pad and from a per-type lap menu; the fold port is already in (§1.9).                                  |

### 1.3 Time markers (M4-2)

**Shape.** A new event `mark`: `{id, type: "mark", at, label?, kind?}`. `at` is the marked instant, stamped like any
tap, and may be backdated like "Lap at…". `label` is optional. `kind` is an open string: this spec writes only
`"mark"`. **A client must treat a `kind` it doesn't know as a plain mark**, so a later kind needs no bump.

**Fold v6, pass 1.** After the duplicate check and the frozen cut-off, a mark is collected, like a move. It never
reaches pass 2: it has no `seg`, opens nothing and never changes `expected_seg`. After pass 3 each mark is judged, in
arrival order:

| Check                                                                   | Effect                                                      |
| ----------------------------------------------------------------------- | ----------------------------------------------------------- |
| The mark is the target of an applied `remove`                           | void `deleted`                                              |
| Its instant (after any move) is before the run's start (after any move) | void `before_start`                                         |
| The run is stopped and its instant is after the end                     | void `after_stop`                                           |
| Its instant is more than 7 days after the start                         | void `too_long`                                             |
| Otherwise                                                               | applied; it is listed in `marks`, sorted by instant then id |

- `remove` may target a mark. `move` may target a mark: its window is (run start, run end or the move's `at`),
  strict; gaps are not walls for a mark.
- A mark on a stopped, unedited run is a **late merge**: timing replaced, revision + 1, `edited` stays false. Like
  `remove`, it is exempt from the `after_stop` check on its own arrival and has no 7-day bound on arrival, only the
  range checks above.
- An edit of times keeps the marks inside the new range, with their ids, and drops the others.
- There is no rename. To change a label, remove the mark and add one.

| Who                    | Behaviour                                                                               |
| ---------------------- | --------------------------------------------------------------------------------------- |
| Old client, new server | 426. A level-3 client decodes event types strictly, so one `mark` would break its feed. |
| New client, old server | Held, §1.9.                                                                             |
| Stats, search          | No number changes. Marks aren't searchable in this pass.                                |
| Live Activity, push    | No content-state change. An applied mark pushes no update.                              |
| MCP                    | `run_action` mark, with optional `label` and `at`.                                      |
| PWA later              | A "Mark" control and ticks on its timeline.                                             |

### 1.4 The bad-data flag (M5-1)

Two flags, both named `excluded`.

**Per entry.** `entries.excluded`, set through `EntryCreate`, `EntryUpdate` (it bumps the revision like any update,
and works offline through the entry outbox) and MCP. It applies to any entry, timed or not.

**Per lap.** A lap lives in the run, and a late merge re-projects the timing from the events. So the flag is a run
event, not an entry field: `exclude`: `{id, type: "exclude", at, target, excluded: bool}`. `target` is the event that
opened the segment: a `lap` or `next` event, or the start event (the run id) for the first segment. Steps can be
flagged too.

**Fold v6.** `exclude` is an arrival-ordered edit, like `remove`:

- Pass 1: void `no_target` unless the target was seen before it and is a start, next or lap. Frozen cut-off as usual.
- After pass 3: void `deleted` if the target is removed; void `no_target` if the target opened no segment (a stale
  tap). Otherwise applied. The **last applied** `exclude` of a target wins.
- The segment (closed or open) carries `excluded`. A removed lap's flag goes with it; the merged segment keeps the
  earlier segment's flag.
- On a stopped, unedited run it is a late merge that keeps `edited` false. On an edited run it is void `run_edited`;
  there the client toggles the flag with an Edit-times write that keeps every instant and sends
  `TimingEditSegment.excluded`.

**What "excluded" means, everywhere:**

| Place                                                    | An excluded entry                                                                                    | An excluded lap                                                                                           |
| -------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| Entry lists, search, export, feed                        | Listed, with a "Bad data" badge. Export gains an `excluded` column. `EntryFilters.excluded` filters. | The lap row shows the badge.                                                                              |
| Counts (entries, runs per day)                           | Counted. `TopicTiming.runs` counts it; `excluded_runs` says how many.                                | Counted as a lap of its run.                                                                              |
| Question stats (mean, min, max, option counts, text)     | Left out.                                                                                            | Not applicable.                                                                                           |
| Timing summaries (total, steps, lap types, laps, paused) | Left out.                                                                                            | Left out of its lap type's and step's numbers.                                                            |
| `series`                                                 | Present, `excluded: true`.                                                                           | The point's `lap_types` sum leaves it out; `counted_ms = active_ms −` the excluded segments' active time. |
| Live sums and target progress                            | Not applicable.                                                                                      | Left out.                                                                                                 |
| The run's own clock and total                            | Unchanged.                                                                                           | Unchanged: the time happened.                                                                             |
| Cycles                                                   | Not applicable.                                                                                      | Still part of its cycle.                                                                                  |

| Who                    | Behaviour                                                                                                                                                             |
| ---------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Old client, new server | 426.                                                                                                                                                                  |
| New client, old server | `exclude` events and `excluded` on entry writes are held, §1.9. A response without `excluded` decodes as false.                                                       |
| MCP                    | `update_entry` and `create_entry` take `excluded`; `list_entries` takes the filter; `run_action` exclude. The instructions gain one paragraph with the table's rules. |
| PWA later              | A toggle on the entry, a row action on a lap, a badge, a filter, hollow points on charts.                                                                             |

### 1.5 Moving the start and the end (M4-1)

lap-move.md §3.3 leaves `start` and `stop` out of a move's targets. The owner asked for start and end handles, live
and after. Fold v6 adds them to pass 3:

| Target                    | Window (strict, `lo < to < hi`)                                                                                                                                             | Also                                                                                        |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| The start event           | `lo` = the original start − 24 h. `hi` = the first segment boundary, the first pause's start, the first gap edge, the run's end, or the move's `at`, whichever is earliest. | `end − to` must stay within 7 days, else `out_of_range`.                                    |
| The current terminal stop | `lo` = the last segment boundary, the last pause's end or the last gap edge, whichever is latest. `hi` = the move's `at`.                                                   | Only the stop named by `terminal_id`. A reopened stop is a gap edge: `no_target`, as today. |

- **A run stopped while paused.** The terminal closes the open pause, so that pause's end **is** the stop. It
  follows a moved stop: the pause's end becomes `to`. The stop's `lo` is then that pause's **start**, not its end,
  so the stop can move both ways and the extra time stays paused.
- **The 7-day bound holds for both ends.** After any move of the start or the stop, `end − start` of the moved pair
  must be at most 7 days, else the move is void `out_of_range`. The server checks the same on the late merge.
- Pass 2 still runs on **original** instants. `before_start` and `after_stop` are judged against the original start
  and stop, so a moved start or end never revives or kills a tap.
- The rebuild uses the moved `b_0` and `b_end`. `RunState.started_at`, `ended_at`, `runs.started_at` and, on a stopped
  run, the entry's `captured_at` (T1) follow. It is a late merge; `edited` stays false.
- Live, the start is draggable. The end doesn't exist yet: "now" is not a handle.

Old and new clients: as §1.2. No new fields. MCP: the `move` paragraph names the two new targets.

### 1.6 Cycles and bowls (M6-1)

**A cycle is derived, never stored.** One shared pure function, pinned by `run-cycle-vectors.json`:

> Over the lap segments in time order, a new cycle starts at every lap whose type is the timer's **first** lap type,
> and at the first lap of the run. Steps belong to no cycle. With fewer than two lap types there are no cycles.

So Inhale → Rest → Inhale → Hold → Exhale → Rest is two cycles, and two Inhales in a row are two cycles.
`TimingSeriesPoint.cycles` is the count.

**A bowl is one run.** The owner confirmed it on 2026-12-30 (O1, §8): one saved session is one bowl. It means:

| The owner's ask (F13)              | How it is met                                                                                                                                                                                                                               |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A level above the lap              | The run. `Timer.run_noun` ("Bowl") renames "run" in the UI for that topic: "New bowl", "Bowls per day".                                                                                                                                     |
| Auto-end a very long stretch       | `Timer.auto_end_ms`: stuck on any stage for that long ends the run. See below.                                                                                                                                                              |
| "Same bowl or new bowl" on restart | New bowl is a `start`. Same bowl is a `reopen`: after an automatic end it undoes the stop completely (below); after a stop the owner made, it is today's resume, where the gap becomes a pause. §2.7 puts the choice in front of the owner. |
| The target counts per bowl         | Per run, which is what the first PR built. §1.7 moves it onto the timer.                                                                                                                                                                    |
| Bowls over time                    | The Overview's runs per day, week and month (§2.11).                                                                                                                                                                                        |

**Auto-end (the owner's rule, O2, §8).** "Stuck on ANY stage for more than 5 minutes is an 'I forgot' and should
trigger a stop, as long as I can resume it easily (without losing any time)."

The design is deliberately small: **an automatic end is an ordinary stop that the server sends, and "Carry on" is the
existing reopen with one flag.** There is no new terminal rule, no conditional stop and nothing that reopens a run by
itself. The second review's findings R1 to R6 and R8 are answered point by point at the end of this section.

**When a run is due.** `Timer.auto_end_ms` (null: off; 1 minute to 24 hours). The builder suggests 5:00 when it is
switched on, and Smoke is set to 300000 at release (§6). The fold gives every open run one new output,
`last_activity_at`: the latest of

- the open segment's start (after any move),
- the end of the last closed pause (a resume),
- the `at` of the last applied `reopen`.

A run is **due** when its status is running (never paused) and `now − last_activity_at ≥ auto_end_ms`. The due
instant is `auto_end_at(state, timer) = last_activity_at + auto_end_ms`. It applies to any open segment, a lap of any
type or a step. `last_activity_at` is in `RunState` on the wire, so the rule needs nothing that isn't in the state.

**Who ends it: the server, and only the server.** The scheduler tick takes each open run of a timer with
`auto_end_ms`, locks the run, refolds it, and if it is due stores one ordinary `stop` event: a fresh id,
`at = auto_end_at`, `source: "auto"`, `auto: true`. `auto` is an output field; a client can't send it (422). Clients
never send an automatic stop, so there is no derived id, no duplicate to collapse and no stale sender to validate. A
phone that is offline with a stuck run just keeps counting; when it syncs, the next tick stops the run, backdated to
the due instant.

**The fold treats it as a stop.** Terminal arbitration, `after_stop`, the entry, the late merge: all as for a stop
the owner made. Two things are derived from `auto`, and both are in the timing projection so that a device holding
only the entry has them:

- `Timing.auto_ended` is true while that stop is the run's terminal.
- The segment that stop closed is `excluded` while it is the terminal, unless an explicit `exclude(false)` targets
  it. So the entry counts as a bowl, and the stuck five minutes stay out of that lap type's stats, out of the sums and
  the target, and out of `counted_ms` (the duration trend). A stuck Inhale never makes the 2:00 target look met.

**Late taps are handled exactly as after a manual stop today.** A tap from a device that was offline, arriving after
the automatic stop: stamped before the stop, it is a late merge into the stopped run; stamped after it, it is void
`after_stop`, with today's notice. The run stays stopped and nothing reopens by itself. If the owner then carries on,
the next fold has no terminal there, and those taps apply (effects are recomputed on every fold, timers2.md §3.4).

**Carry on: `reopen` with `gap: "active"`.** `reopen` gains optional `gap`. Absent or `"pause"` is today's resume.
With `"active"`, the applied (stop, reopen) pair takes **no part** as a gap pause and gap resume (timers2.md §3.4)
and is no wall for a move (lap-move.md §3.3). Everything else about a reopen is unchanged: its target must be the
current terminal, `_check_reopen` (one open run per topic), the entry it leaves behind, the restop and the revert by
a discard. So:

- the stuck lap is open again from its **original start**, and the time between the stop and the reopen is active
  time of that lap, not a pause and not dropped;
- `Timing.auto_ended` and the derived `excluded` are gone, because that stop is no longer the terminal;
- `last_activity_at` is the reopen's `at`, so the run gets a fresh `auto_end_ms`;
- the fold accepts `gap: "active"` on a reopen of any stop. The apps send it only for an automatic one.

This reading of "without losing any time" is the coordinator's, and the owner can overrule it. The other reading
is today's resume, where the away time becomes a pause: that is the same button sending no `gap`. Under the reading
used here, a bowl resumed after half an hour away has a half-hour lap: it counts in the sums, the target and the
stats again, and the owner trims it by dragging its end (§2.3) or marks it bad data (§2.8). The resume screen says
what the lap will become before the tap (§2.7).

**The second review, point by point:**

| #   | The finding                                                                                                                   | The answer                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| --- | ----------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R1  | Checking only the opener doesn't prove the run was due (a late pause); a corrected deadline reused the id                     | Nothing is checked against a sender's claim, because only the server sends the stop, from its own fold, under the run's lock. Due is `last_activity_at`, which a resume moves. A pause that arrives late, after the stop, is a late merge like any other; the run stays stopped and Carry on is one tap. Ids are fresh. Vectors: `auto_end_late_pause_before_tick_is_not_due`, `auto_end_late_pause_after_stop_is_late_merge`, `auto_end_deadline_moves_with_resume`.               |
| R2  | A manual stop between the automatic stop and the reopen had no defined treatment                                              | There is no "as if the stop weren't there" rule any more. Arrival order decides, as today: with S (auto), M (manual), R (reopen of S), arrival S, M, R makes M void `already_closed` and R clears S; arrival S, R, M makes M an ordinary stop of the reopened run. A discard reverts an active-gap reopen as it does any reopen. Vectors: `reopen_active_manual_stop_arrives_before_reopen`, `reopen_active_manual_stop_arrives_after_reopen`, `reopen_active_reverted_by_discard`. |
| R3  | Implicit reactivation could open two runs of one topic                                                                        | There is no implicit reactivation. Only an explicit `reopen` opens a run, and it passes `_check_reopen`. Acceptance: `test_auto_end.py::test_late_lap_after_auto_stop_leaves_new_run_alone` (run 1 auto-ends, run 2 starts, a late lap for run 1 arrives: late merge or `after_stop`; run 1 stays stopped; run 2 is untouched). Carry on is not offered while another run of the topic is open.                                                                                     |
| R4  | "The entry is withdrawn" contradicted today's reopen                                                                          | Nothing withdraws an entry. A late tap never reopens. Carry on is a reopen, so the entry is kept at its last stop with all its content and hidden while the run is open, exactly as today (timers2.md §3.6); a restop updates it; a discard reverts to it. This spec adds no stats rule for a reopened run's kept entry. Tests: `test_api_runs.py::test_answers_notes_meta_survive_carry_on_restop_and_revert`.                                                                     |
| R5  | The entry's timing had no automatic-stop marker, so an entry-only device couldn't offer Carry on or skip the gap pause        | `Timing.auto_ended`, and the closed segment's `excluded`, are in the projection. `RunOverlay+Reopen.swift` (`resuming`, `reopenState`) synthesises **no** gap pause when the queued reopen has `gap: "active"`. Tests: `RunLocalViewReopenTests.testEntryOnlyCarryOnSynthesisesNoGapPause`, and the fold vector `reopen_active_from_entry_only`.                                                                                                                                    |
| R6  | Two reopens at different times gave identical states, so the fresh limit couldn't be computed; the id helper lacked the count | `RunState.last_activity_at` is the rearm input, folded and on the wire. There is no id helper. Vectors: `auto_end_rearm_differs_by_reopen_instant` (reopens at 10:00 and 12:00), `auto_end_repeated_carry_on`.                                                                                                                                                                                                                                                                      |
| R8  | The home tile's resume expires 15 minutes after a stop                                                                        | For a run whose timing has `auto_ended`, Carry on is offered on the home tile, the run screen and the entry until **seven days after the run's start** (the existing bound), while the run is unedited and the topic has no other open run. The 15-minute rule still governs stops the owner made. Test: `TileUITests+Resume.testCarryOnOnHomeTileMoreThan15MinutesAfterAutoEnd`.                                                                                                   |

R7 (the pad's write path) is answered in §2.9.

| Who                    | Behaviour                                                                                                                                                              |
| ---------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Old client, new server | 426.                                                                                                                                                                   |
| New client, old server | The timer fields can't be saved yet (§1.9), so nothing auto-ends. A reopen with `gap` is held.                                                                         |
| Stats                  | `cycles` per point. Nothing else changes: a bowl is a run.                                                                                                             |
| MCP                    | `run_action` reopen takes `gap`; `create_topic` and `update_topic` take the timer fields; the instructions explain cycles, `run_noun` and auto-end in three sentences. |
| PWA later              | The cycle function is ported with the fold (§1.9). The UI needs the prompt, the noun and the Carry on button; it sends no automatic stop.                              |

### 1.7 Targets on the timer (M6-2)

`LapType.target_ms` (null: none; up to 24 hours): the target for the **total counted time of that lap type in one
run**. Smoke: Inhale 120000.

- It is part of the topic version, so it syncs and each run is judged against the target of its own version.
- Progress = the sum of the type's laps' active time, the open lap included, excluded laps left out
  (`RunPresentation.lapSums`, which gains the exclusion).
- **Migration of the on-device targets** (`LapTargets`, from the first PR): once the server reports level 4, for each
  topic with a local target and no timer target, the app publishes one topic version that adds it. Publishing a
  version is an online write, not a queued one. **The local value is deleted only after** the app has pulled a topic
  version whose timer holds that target. Until then the local value stays and is what the screen shows. A failed or
  conflicting publish changes nothing and is tried again at the next sync; a per-topic "migration tried" mark
  survives restarts so a publish is never sent twice for one base version.
- Stats: `TimingLapTypeStats.target_ms` (the current version's) and `runs_met` (non-excluded runs in range whose sum
  reached the target of their own version).

Old and new clients: as §1.2 (the builder's target field is disabled while the server is behind, §1.9). PWA later: a target
field in the builder, the bar on the sums.

### 1.8 Lap colours (needed by M1-3 and M3-1)

No wire field. A lap type's colour is its **position** in the timer's lap types, looked up in a palette of eight
entries added to `shared/themes.json` as `lap_palette` (light and dark values, generated by `make themes` for iOS and
the PWA). Steps use shades of the topic's tint. The Live Activity's content state gains optional `lap_index: int` and
`cycle: int` (§2.5), in pushes too, because the widget has no timer; `CONTENT_STATE_VERSION` stays, since the fields
are optional.

### 1.9 Compatibility and the level

- **Why a bump.** `mark` and `exclude` are new event types, which installed builds decode strictly; a level-3 fold
  would also mislabel a typed lap. Same reasoning as lap-move.md §3.7.
- **Old client, new server.** 426 before the route runs. iOS shows "Update required" and holds its queue. A PWA tab
  reloads.
- **New client, old server.** This happens for real: the app ships first (§6). Rule: **every outbox item carries the
  level it needs** (`needs_level`: 4 for a `lap` with `lap_type`, a `mark`, an `exclude`, a `reopen` with `gap`, a move of
  start, stop or a mark, an entry write with `excluded`; 3 for any other `move`). **An item whose level is above the server's reported level isn't sent.** It stays queued, and so does
  everything queued after it for the same run or entry. The local fold already shows its effect. The sync status shows
  "Waiting for the server update". When the server reports the level, the queue drains in order.
- **Online-only writes are gated, not queued.** Publishing a topic version and Edit times never go through the
  outbox. While the server is behind: the builder's three new fields (§2.7) are shown disabled with "Waiting for the
  server update"; Edit times on a run with a named lap, a flag or a mark is disabled with the same line (it would
  need `TimingEditSegment.lap_type` and `.excluded`, which the old server refuses); other Edit-times saves send no
  new field. The target migration (§1.7) waits.
- **The PWA in this PR.** The web minimum rises to 4 too, so the PWA must read level-4 data correctly now: `fold.ts`
  ports fold v6 from the vectors, the generated client and zod schemas are refreshed, the types gain the new fields,
  and unknown `mark.kind` is tolerated. Its Edit-times editor keeps `lap_type` and `excluded` (§1.2). It shows marks
  nowhere and sends no other new shape. That is the whole of the PWA's share of PR 2.
- **`compat/supported-clients.json`.** Builds below level 4 may be dropped in the bump PR; they are skipped either way.
- **OpenAPI.** New enum values and optional fields. No `openapi-break-approvals.txt` entry.

### 1.10 Vectors and fixtures

| File                                                                      | Change                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| ------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `shared/fixtures/run-fold-vectors.json`                                   | New v6 cases: `typed_lap_basic`, `typed_lap_skips_stage`, `typed_lap_unknown_key`, `untyped_equals_v5`, `typed_then_untyped_rotates`, `typed_remove_keeps_names`, `mark_applied`, `mark_before_start`, `mark_after_stop`, `mark_removed`, `mark_moved`, `mark_late_merge`, `exclude_lap`, `exclude_first_segment`, `exclude_last_wins`, `exclude_removed_target`, `exclude_open_segment`, `move_start_earlier`, `move_start_later`, `move_start_out_of_range`, `move_stop`, `move_stop_reopened_is_no_target`, `auto_stop_is_an_ordinary_stop`, `auto_stop_excludes_while_terminal`, `auto_stop_sets_auto_ended`, `reopen_active_restores_lap_whole` (no pause, original start, no exclusion), `reopen_active_is_no_wall`, `reopen_pause_unchanged`, `reopen_active_manual_stop_arrives_before_reopen`, `reopen_active_manual_stop_arrives_after_reopen`, `reopen_active_reverted_by_discard`, `reopen_active_from_entry_only`, `reopen_active_revives_after_stop_taps`, `last_activity_at_cases`, `lap_removed_within_grace_is_unbroken` (§2.9), `move_stop_paused_run`, `move_stop_seven_days`, `no_lap_types_unchanged`, `laps_after_steps`. Every existing case must still pass unchanged. |
| `shared/fixtures/run-cycle-vectors.json`                                  | New.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `shared/fixtures/run-auto-end-vectors.json`                               | New, read by the server's tests only (clients don't compute it): `auto_end_any_lap_type`, `auto_end_paused_never_due`, `auto_end_late_pause_before_tick_is_not_due`, `auto_end_late_pause_after_stop_is_late_merge`, `auto_end_deadline_moves_with_resume`, `auto_end_rearm_differs_by_reopen_instant`, `auto_end_repeated_carry_on`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `shared/fixtures/timing-stats-vectors.json`                               | Excluded entry, excluded lap, `counted_ms`, `cycles`, `target_ms`, `runs_met`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `shared/fixtures/stats-vectors.json`, `entries-vectors.json`              | Excluded entries: counted, left out of aggregates, filterable.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `shared/fixtures/stats-chart-vectors.json`                                | Runs per day, week, month; the trend's median and quartiles (§2.11).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `shared/fixtures/live-activity-vectors.json`, `apns-payload-vectors.json` | `lap_index`, `cycle`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| `shared/fixtures/api/`                                                    | New `recordRunEvent.lap_typed.json`, `.mark.json`, `.exclude.json`, `.stop_auto.json`, `.move_start.json`, `.move_stop.json`, `updateEntry.excluded.json`; `getRun`, `listRuns`, `listChanges.run`, `getEntry.v1_timing`, `getTopicTiming`, the topic fixtures and `getClientVersions` regenerated.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| `shared/fixtures/requests/`                                               | A request golden for each new `recordRunEvent` shape and for `updateEntry.excluded`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |

## 2. iOS design

### 2.1 The run screen, rebuilt (M3-3)

Top to bottom, on an open run. Everything down to the sums fits above the fold at the default text size on the
smallest supported iPhone; a UI test checks it.

| #   | Block            | Notes                                                                                                                                                                                                                 |
| --- | ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | State and clocks | §2.5: the lap type's name in its colour with the cycle number beside it, the lap clock (big), the total (small), the alert line.                                                                                      |
| 2   | Timeline         | §2.2, `regular` style, 56 pt. Follows "now". Tap a lap to select it. Cycle brackets under it.                                                                                                                         |
| 3   | Input            | The hold pad or the buttons, by input mode (§2.9). Then Pause, Mark, Stop and the overflow.                                                                                                                           |
| 4   | Sums             | Time per lap type against the timer's target (§2.7), as stacked columns that share the timeline's colours (the "accumulating column" of F11).                                                                         |
| 5   | Table            | Steps, then laps newest first, **grouped by cycle** under a "Cycle 4" header row when the timer has cycles. Rows swipe and open row actions (§2.6). A selected lap is highlighted in both the table and the timeline. |

The idle screen keeps the pad or Start, and gains the "Same bowl / New bowl" choice when a run of the topic is
resumable (§2.7). `RunScreen.swift` is split: `RunHeader.swift` (block 1), `RunInputArea.swift` (block 3),
`RunScreen.swift` keeps layout and actions.

### 2.2 The timeline (M3-1)

One model and one view, used by the run screen, the home card and the entry detail.

**Model** (`QuickrCore/Runs/RunTimeline.swift`, pure, tested on the Mac):

```swift
public struct RunTimeline: Sendable, Hashable {
    public struct Span: Sendable, Hashable, Identifiable {
        public var id: String          // the opener's event id; the run id for the first
        public var kind: RunSegmentKind
        public var lapType: String?
        public var colorIndex: Int?    // position in the timer's lap types; nil for a step
        public var label: String
        public var start: Int
        public var end: Int?           // nil: open, drawn to `now`
        public var excluded: Bool
        public var cycle: Int?         // 1-based
    }
    public var start: Int
    public var end: Int?
    public var spans: [Span]
    public var pauses: [RunPause]      // the open pause included, ending at `now`
    public var gaps: [ClosedRange<Int>]
    public var marks: [RunMark]
    // `runId` names the first span; the open span's id is `RunOpenSegment.eventId` (§1.1), else `runId`.
    public static func make(runId: String, state: RunState, timer: TopicTimer?, now: Int) -> RunTimeline
    public static func make(runId: String?, timing: Timing, timer: TopicTimer?) -> RunTimeline
}
```

**View** (`QuickrUI/Components/TimelineBar.swift`):

```swift
public struct TimelineBar: View {
    public enum Style { case compact, regular, editor }
    public init(_ timeline: RunTimeline, now: Int?, style: Style,
                selection: Binding<String?> = .constant(nil),
                edit: TimelineEdit? = nil)
}
public struct TimelineEdit {                       // nil: read-only
    public var window: (TimelineHandle) -> ClosedRange<Int>?   // nil: not movable
    public var move: (TimelineHandle, Int) async -> Bool
}
public enum TimelineHandle: Hashable { case start, end, boundary(String), pauseStart(String), pauseEnd(String), mark(String) }
```

| Aspect           | Rule                                                                                                                                                                                  |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Colour           | A lap is its type's palette colour (§1.8); a step is a shade of the topic tint. An excluded span is drawn at 35% with a diagonal hatch.                                               |
| Pauses and gaps  | A pause is a lighter band over its span. A gap (a reopened stop) is a break mark and takes a fixed 12 pt, whatever its length.                                                        |
| Marks            | A tick through the bar with a dot above it; its label shows when selected.                                                                                                            |
| Cycles           | A thin bracket under each cycle, numbered when it is at least 24 pt wide. The open cycle's bracket is drawn in the ink colour, the closed ones quieter. `compact` omits them.         |
| Scale: fit       | The whole run fills the width. Default for `compact` and for `editor` on open.                                                                                                        |
| Scale: follow    | A fixed 6 pt per second, scrolled so "now" sits at 80% of the width. Default for `regular` once the run is longer than the width at that scale.                                       |
| Zoom and scroll  | Pinch and horizontal scroll in `regular` and `editor`. A double tap returns to the default.                                                                                           |
| Small spans      | A span is at least 2 pt. Neighbours that would each be under 2 pt draw as one striped block.                                                                                          |
| Long runs        | Above 400 spans, off-screen spans aren't built.                                                                                                                                       |
| Live growth      | The open span's right edge follows `RunTicker`; nothing else redraws per tick.                                                                                                        |
| Styles           | `compact`: 10 pt, no interaction, for the home card (one accessibility element). `regular`: 56 pt, selection. `editor`: 72 pt, selection and handles.                                 |
| Reduce Motion    | The bar steps once a second instead of growing smoothly.                                                                                                                              |
| VoiceOver        | The bar is a container. Each span is an element: "Inhale 3, 12 seconds, cycle 3, bad data". Each handle is an adjustable element (§2.3). A summary element reads the totals per type. |
| Colour-blind use | Type is never colour alone: a selected span shows its label, and the bracket row carries the type's initial when the span is 16 pt or wider.                                          |

Embedding: the run screen (`regular`, with `edit` once a lap is selected), the home card (`compact`, under the two
clock rows, replacing the one-line sums when the card is narrow), the entry detail (`editor`, above the lap table).
The Live Activity doesn't get it in this pass.

### 2.3 Drag handles (M4-1)

- Selecting a span shows a handle on each of its two edges. In `editor` style the run's start and end handles are
  always shown. A pause's edges get handles when the pause is selected.
- A drag shows the instant in a loupe above the finger, to a tenth of a second, and the two neighbouring durations
  changing. The handle stops at its window (lap-move.md §3.3's `window`, plus §1.5's), with one haptic tick at the
  stop. Release sends one `move`. The local fold shows it at once.
- A handle with no window (a gap edge, a boundary with no event id, a stored pre-v2 timing) is drawn hollow and
  doesn't move. A tap on it says why.
- On an entry, moves need the run's events (lap-move.md §3.5). Without them the handles are hollow, with "Connect to
  move times."
- **Exact entry and VoiceOver.** The selected span's callout has "Adjust time…", which opens lap-move's adjust-time
  sheet for that boundary. A handle is an adjustable element: one step is one second, and its value reads the instant
  and both neighbour durations.
- **Undo.** After a release, an Undo toast for five seconds sends a `move` back to the previous instant.
- Live, a drag of the newest boundary can't go past "now". The run's end can't be dragged while the run is open.

### 2.4 Markers on screen (M4-2)

- **Mark** is a control beside Pause. A tap marks "now", with a light haptic. A long press opens the adjust-time
  sheet ("Mark at…") with an optional label.
- Marks show on every timeline and as rows in the lap table, at their place in time ("Mark · 3:12 · label").
- A selected mark's callout has Move (the handle, or the sheet) and Remove. Mark rows swipe to remove.
- The Live Activity and the widget show nothing for a mark.

### 2.5 The lap's state and the cycle count (M1-3, F20)

The current state is the largest word on every surface, in the lap type's colour; the next state is smaller than it.
The cycle number is part of that state line, not a badge added beside it: for a timer with cycles it **replaces** the
lap's own ordinal ("Inhale 4" already means the fourth Inhale, which is the fourth cycle).

| Surface                       | Change                                                                                                                                                                                                                                                                                                                                                                                                             |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Run screen                    | One line above the lap clock: the lap type's name at title size in its colour, then the cycle number at the same size in the ink colour, captioned "cycle" ("Inhale · 4"). Paused shows "Paused" in the neutral colour, with the type smaller. The primary button reads "Lap" with "next: Hold" as a caption. The number rolls over with a short scale animation when a new cycle starts (not with Reduce Motion). |
| Home card                     | The "NOW" row's value is the coloured name and the cycle number; a 4 pt bar in that colour runs down the card's leading edge. The button's "→ Inhale" becomes a caption.                                                                                                                                                                                                                                           |
| Live Activity, Dynamic Island | The label is tinted by `lap_index` and followed by `cycle`; the compact leading view is a dot in that colour, the compact trailing view the cycle number.                                                                                                                                                                                                                                                          |
| Topic widget                  | The same tinted label and number.                                                                                                                                                                                                                                                                                                                                                                                  |
| Stopped run, entry detail     | "6 cycles" in the summary row, beside the total.                                                                                                                                                                                                                                                                                                                                                                   |

The colour has a contrast check on the card and the Lock Screen backgrounds in light and dark (a `QuickrDesignTests`
case over the generated palette).

### 2.6 Home search, swipe to remove, and row editing (M1-5, M1-6, F18)

- **Home.** The order becomes: search, Active now, Due now, Topics. "Due now" isn't drawn when it is empty.
- **Swipe to remove**, on lap rows of the live table and of the entry detail, and on mark rows. A full swipe removes.
  It calls today's `remove`, and an Undo toast offers to put it back for five seconds; undo isn't a new event: the
  remove is held for those five seconds and dropped on Undo. The first segment has no opener, so its row doesn't
  swipe. The tables are stacks inside a card, not a `List`, so the stream builds one small swipe-row component in
  `QuickrUI` and uses it in both places. VoiceOver gets "Remove" as a custom action on the row.
- The same swipe row carries a second action on lap rows: **Bad data** (§2.8).

**Row actions (F18).** A tap on a lap row, live or on an entry, selects it on the timeline and opens its actions.
None needs a new event:

| The owner's case                            | Action                                                                                                  | What it sends                                                                                                                                                                                                               |
| ------------------------------------------- | ------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A "fake lap" from a mis-click               | **Remove, time to previous** (also the swipe)                                                           | `remove` of the lap's opener: the lap merges into the one before it.                                                                                                                                                        |
| Delete a lap, give its time to the next one | **Remove, time to next**                                                                                | `remove` of the lap's opener, then a `move` of the next lap's opener back to where the removed lap began. The outbox sends them in order; if only the first lands, the state is the "time to previous" one, which is valid. |
| One lap split over two by a stray tap       | The same two removes: pick the half to drop                                                             | As above. With named laps the survivor keeps its own type (§1.2).                                                                                                                                                           |
| A point is at the wrong time                | **Move start…** or the handle                                                                           | `move` (§2.3).                                                                                                                                                                                                              |
| A lap that should have been two             | Live, on the open lap: **Lap at…** (today's backdated lap). On a closed lap: Edit times after the stop. | Splitting a closed lap live would need an insert event; not in this pass (§4.10).                                                                                                                                           |
| A lap that shouldn't count                  | **Bad data**                                                                                            | `exclude`.                                                                                                                                                                                                                  |

The action list shows what each will do in times, not in words alone: "Rest 3 becomes 0:52".

### 2.7 Bowls, auto-end and targets on screen (M6-1, M6-2)

- **Noun.** Where the UI says "run" for a topic with `run_noun`, it says the noun: "Bowl 12 · today", "New bowl".
- **Builder.** The timer editor gains "Called" (the noun), "End automatically after" (a duration, off by default) and,
  on each lap type, "Target per {noun}". Changing them makes a topic version, like any timer change.
- **Builder.** "End automatically after" suggests 5:00 when switched on, with the caption "Stops the {noun} when one
  stage runs this long with no tap. You can carry on without losing time."
- **Auto-end.** The server ends a due run (§1.6); the app sends nothing. The stop reaches the phone by push and by
  the feed, backdated to the due instant. Offline, the run keeps counting and is ended, backdated, after the next
  sync.
- **After an automatic end, one tap carries on.** The stopped run shows a banner on the run screen, the home tile and
  the entry's detail: "Ended automatically · Rest 4 ran 5:00 with no tap", with one primary button, **Carry on**. Under
  the button, one line says what the tap does: "Rest 4 continues from 14:02 · it will be 31:40". The tap sends one
  `reopen` with `gap: "active"`; the lap, the clocks, the sums and the timeline are back as if the stop had never happened (§1.6). Meanwhile
  the entry lists the stuck lap with the "Bad data" badge and "ended automatically", and its total leaves it out.
- **How long Carry on is offered.** Until seven days after the run's start, on all three surfaces, while the run is
  unedited and the topic has no other open run. `RunPresentation.resumable` gains this case for a timing with
  `auto_ended`; its 15-minute rule for the tile and the run screen still governs stops the owner made. On a device
  that holds only the entry, Carry on works from the timing alone (§1.6, R5).
- **Same bowl or new bowl.** When the topic's last run is resumable (`RunPresentation.resumable`), the
  idle run screen and the home tile offer both: **New bowl** (start) and **Same bowl · 1:12 of 2:00** (reopen). After
  an automatic end, Same bowl is the **Carry on** above and comes first. After a stop the owner made, New bowl comes
  first and Same bowl is today's resume (the gap is a pause). The hold pad's first press means New bowl; Same bowl is
  a button above the pad. Nothing asks in a dialog: the pad's first press must stay instant.

- **Targets.** `LapSumsRow` reads the target from the run's timer version. A tap on a type opens the builder's target
  field instead of the on-device editor. `LapTargets` is deleted after its migration (§1.7). Reaching a target gives
  one success haptic and turns the column green; it never stops the run.

### 2.8 Bad data on screen (M5-1)

- **Entry.** A "Bad data" toggle in the entry's details section, and a swipe action in entry lists. Lists show a
  badge. The entries filter gains "Bad data: hide / show / only".
- **Lap.** The swipe row's second action, and the selected span's callout, live and on the entry. The row shows the
  badge and its time struck through in the sums.
- **Charts.** An excluded run is a hollow point; excluded laps don't feed a lap type's cards.

### 2.9 The hold pad, shipped (M7-3, F19)

**Who gets it.** A timer with no steps and two or more lap types. Stages map by position:

| Gesture                                    | Opens                                                     |
| ------------------------------------------ | --------------------------------------------------------- |
| Press                                      | The 1st lap type                                          |
| Each slide past the ring, in any direction | The next lap type in order, up to the one before the last |
| Lift, from any stage                       | The last lap type, by name                                |

For Smoke: press Inhale, slide Hold, slide again Exhale, lift Rest.

**Typed laps.** Each stage reached sends one `lap` naming its type (the press on an idle topic sends `start`). A stage
passed over sends nothing. The prototype's `lapsToReach` is deleted. Its `padLaps`, the one write path that skips the button cooldown, is kept
and widened (below). While the server is behind, the
laps are queued and held like any level-4 item (§1.9); the screen is correct from the local fold.

**Shape (F19).** The pad is a circle that fills the input block's width at rest. On a press it **shrinks around the
finger** to a ring centred on the press point. The ring is the swap line: crossing it changes the stage. The ring
then re-centres on the finger for the next swap.

- **The ring's radius depends on speed.** A slow drift needs 64 pt to count; a flick needs less, down to 28 pt at
  600 pt/s and above, linear between. The drawn ring shows the slow radius; the faster threshold is felt, not drawn.
  This keeps a resting finger's wobble from swapping, and makes a deliberate flick short.
- **Direction doesn't matter (the owner's rule, O3, §8).** A slide past the ring in any direction opens the next
  stage in order. Once the stage before the last is open, a further crossing does nothing: only the lift opens the
  last.
- The stage's name and colour fill the ring; the next stage's name sits outside it, all the way round.

**Gesture rules.**

- Stages only move forward within one press. Nothing goes back.
- The lift names the last type directly. So stages skipped by lifting record nothing: Inhale then lift is Inhale,
  Rest.
- Two quick crossings pass through a stage, and that stage is recorded as a short lap: Inhale, a brief Hold, Exhale.
  The owner accepts this. The Undo chip (below) or the row's "Remove, time to next" (§2.6) clears it.
- A haptic on each stage and a different one on the lift.
- The screen doesn't scroll while a finger is on the pad. A system-cancelled touch (a call, an alert) counts as a lift.

**The pad's write path (R7).** A button tap goes through `RunActions.tap`, which drops a second tap inside the
450 ms cooldown. Pad gestures are deliberate and can be closer than that: two quick crossings, a lift right after a
slide, a re-press right after a lift. So the pad writes through its own path, the successor of `padLaps`:

```swift
public enum PadEvent: Sendable, Hashable {
    case start                              // the press on an idle topic
    case lap(lapType: String, at: Int)
    case remove(target: String, at: Int)    // the re-press inside the grace window, the Undo chip
}
extension RunActions {
    /// Writes pad events one after the other, with no cooldown. Returns how many were written.
    public func pad(_ events: [PadEvent], topic: TopicRef, run: LocalRun?) async -> PadWriteResult
}
```

- **Serialised.** One chain per run: each call waits for the one before it, so events are written in gesture order.
- **No cooldown, and it doesn't start one** for the buttons. The busy guard for stop, discard and reopen still holds.
- **Stamps** go through today's `RunWrites.stamp`, so they stay strictly increasing per device even for two events
  in one millisecond.
- **Targets.** A `remove` waits in the outbox for the queued lap it names, as every remove does.
- **Failures are reported.** `PadWriteResult` says which event failed; the pad returns to the last written stage and
  shows "That wasn't saved". The optimistic display (§3.2) is dropped for the events that weren't written.
- It is tested through the real writer and outbox, not only the gesture model (§4.3, §4.7).

**The lift's grace window (the owner's rule, O4, §8).** "If it's lifted for less than 5 seconds I should be able to
re-press to resume the same sub-lap I'd lifted from with no pause."

- **What the owner sees.** On a lift the ring doesn't snap back to the full circle. It **grows back over 5 seconds**,
  as a countdown, still in the colour of the stage the finger left, with "Press to continue Hold". When it reaches
  full size the window is over and the pad is the Rest pad. With Reduce Motion the ring steps once a second and shows
  the seconds left.
- **A press inside the window** resumes the **same stage** the finger left, as one unbroken lap: no Rest, no pause,
  and the stage's clock includes the seconds the finger was up. The press carries on as a normal press (it can slide
  on to the next stage).
- **No press inside the window:** Rest stands, and it started **at the instant of the lift**, not five seconds later.
- **How it is written: Rest is sent at once, and undone on a re-press.** The lift writes the Rest `lap` at the lift
  instant, exactly as today. A press inside the window writes one `remove` of that lap, which merges it back into the
  stage before it (timers2.md §3.2): the result is one segment from the stage's original start, with no trace of the
  Rest. The vector `lap_removed_within_grace_is_unbroken` pins that. The other way (hold the lap back for five
  seconds, then send it backdated) was rejected:

  | Case                                                | Sent at once, undone on re-press (chosen)                                                                                                                   | Held back, then backdated                                                                                 |
  | --------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
  | The app is backgrounded or killed inside the window | Rest is already written, from the lift instant. Correct.                                                                                                    | The lap exists only in memory: it is lost, and the stage runs on for ever, until auto-end.                |
  | Offline                                             | Both events queue; the `remove` waits for its target, as every remove does.                                                                                 | Works, but only if the pending lap is also persisted, which is the first column with extra steps.         |
  | Live Activity, widget, other devices                | They show Rest within the usual delay, which is what happened in all but the re-press case. On a re-press they return to the stage with its original start. | They show the old stage for five seconds after every lift: late on every cycle to be right on a rare one. |
  | The record                                          | Two events for a re-press (a lap and its remove). The timing holds neither.                                                                                 | One event.                                                                                                |

- **What shows during the window.** The state line, the clocks, the sums, the timeline and the Live Activity all show
  **Rest**, counting from the lift: they show what is recorded. Only the pad shows the countdown and the stage it
  would resume. On a re-press they all return to the stage at once, with its clock where it would be had the finger
  never left; Rest's sum drops back. Nothing eases: it is a correction the owner asked for, made under their finger.
- **Starting a new cycle inside the window.** A press inside the window always resumes. For a new Inhale sooner than
  five seconds after a lift, the countdown carries a small "New Inhale" button; it ends the window and opens Inhale.
  Buttons mode has no window.
- **The window ends early** when the app leaves the foreground, the run is paused or stopped, or another device's
  event for the run arrives. Rest stands in each case.
- **Every lift has a window**, also a second lift after a re-press. Each re-press is one more lap-and-remove pair.
- **Auto-end.** The window is seconds and auto-end is minutes, so neither triggers the other. A stage resumed by a
  re-press keeps its original start, so its auto-end clock was never reset by the lift. If the run was auto-ended and
  carried on (§2.7), the pad is the full circle: there is no window to resume.
- **This replaces the slipped-finger regrab** of the earlier draft (one second) and the "Undo Rest" chip: the window
  is both, and five seconds long.

**A wrong slide.** For 5 s after a slide opens a stage, the pad shows "Undo Hold" (the stage just opened). It sends a
`remove` of that lap, so the stage before it carries on unbroken. This is the only chip left on the pad.

**Input mode.** A two-way switch above the input block: **Pad** or **Buttons**, remembered per topic on the device,
Pad by default where it is offered. Buttons is today's tap mode, unchanged, plus a long press on Lap that lists the
lap types to open one by name.

**VoiceOver and Switch Control.** The pad is one element, "Hold pad, Inhale", with a custom action per lap type. Each
sends the typed lap. With VoiceOver on, the mode defaults to Buttons.

### 2.10 The rhythm view, a prototype (M7-2)

Too vague to build as a feature: there is no intensity input and no agreement on what the track means. The smallest
cut that closes the item as "prototyped":

- Behind a Debug setting, "Rhythm track (prototype)".
- While the pad is pressed, the finger's distance from the ring's centre, as a share of the ring's radius (0 to 1),
  is sampled ten times a second as "intensity", and drawn as a scrolling line above the pad, over the last 30 s,
  coloured by stage. It reads only movement inside the ring, so it changes nothing about the swaps (§2.9).
- Nothing is stored, synced or put on the wire. The samples die with the screen.
- The owner tries it on TestFlight and says what it should mean. That answer starts a spec of its own.

### 2.11 The Overview's charts (M5-2)

In the Timing section of a timed topic, from `getTopicTiming`'s `series` (one point per run in range, with
`excluded`, `counted_ms`, `cycles`):

| Chart          | Design                                                                                                                                                                                                                                                |
| -------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Runs over time | Bars: the number of runs per bucket. A grain switch: Day, Week (ISO, Monday first), Month, in the device's time zone. Excluded runs count, drawn as a lighter cap on the bar. The title uses the noun: "Bowls per week".                              |
| Duration trend | Per bucket: the median of `counted_ms` as a line, the quartiles (25% to 75%) as a band. A "Points" switch overlays each run as a dot; excluded runs are hollow and feed neither the line nor the band. A bucket with one run draws a dot and no band. |

The bucketing and the quartile rule (linear interpolation, as `median` does today) are pinned by
`stats-chart-vectors.json`, so the PWA draws the same numbers. Each chart has the existing chart accessibility
summary and a data table for VoiceOver. This replaces "average run length per day".

## 3. Instant response (M2)

### 3.1 M2-1: measure first

The cause of F10 isn't known. The app already folds queued events into the local view, so the delay is somewhere
between the touch and the pixels, or in the Live Activity's path. Nothing in M2-2 to M2-4 starts before the numbers
exist.

**Instrumentation** (`QuickrData/Session/RunLatency.swift`, `OSSignposter`, subsystem `quickr`, category
`run.latency`; compiled in, with no cost when no tool is recording):

| Interval          | From                                                         | To                                                                                            |
| ----------------- | ------------------------------------------------------------ | --------------------------------------------------------------------------------------------- |
| `tap.write`       | Touch-down (the control's action or the pad's gesture start) | The local write commits                                                                       |
| `tap.state`       | Touch-down                                                   | The run's observation delivers the new `LocalRun` on the main actor                           |
| `tap.frame`       | Touch-down                                                   | The first frame that shows the new state (a `CADisplayLink` tick after the view's `onChange`) |
| `tap.activity`    | Touch-down                                                   | `Activity.update` returns for that run                                                        |
| `intent.activity` | A Live Activity or widget intent's `perform()` starts        | `Activity.update` returns                                                                     |
| `tap.ack`         | Touch-down                                                   | The server's answer is applied                                                                |
| `correction`      | An event, not an interval                                    | The size in ms of any change to a shown clock's base when an ack or a pull lands              |

The last 200 samples of each are kept in memory and shown on a Debug screen ("Run latency": median, p95, worst), and
added to the feedback diagnostics. `PerfRunTapUITests` records them with `XCTOSSignpostMetric` on the CI simulator; a
device pass by the owner (twenty taps on the app, twenty on the Lock Screen) gives the numbers that count.

**Budget:**

| Path                                              | Budget, p95                                                                                         |
| ------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| `tap.frame`, app (run screen, home card, pad)     | 33 ms (two frames at 60 Hz). The state change itself is committed in the touch's own run-loop turn. |
| `tap.activity`, app                               | 150 ms                                                                                              |
| `intent.activity`, Lock Screen and Dynamic Island | 400 ms, of which the app's own work is at most 100 ms; the rest is the system starting the process  |
| Widget                                            | The reload is requested within 150 ms. When the system redraws isn't ours to promise.               |
| `correction`                                      | Under 100 ms is invisible. Above that, M2-4 applies.                                                |

The M2-1 sub-PR ends with a table of measured against budget in its description. That table decides which of the
following are built.

### 3.2 M2-2: the optimistic path in the app

Built if `tap.frame` is over budget. The expected cause is the write and the observation hop coming before the view
changes.

- Today `RunWrites` makes the event's id and stamp inside its transaction, and `RunActions` keeps its writer and
  guards private. So the skeleton (§4.2) lands an explicit two-step interface in `RunActions`, owned by stream 2:
  `prepare(_ type:run:lapType:) -> PreparedTap?` (synchronous, main actor: the guards, a fresh id, the stamped `at`,
  and the folded state) and `commit(_ prepared: PreparedTap) async -> OutboxEnqueueResult?` (the write, with that id
  and `at`). `RunWrites.tap` gains optional `id` and `at` parameters for it. Stream 7 calls these two; it edits
  neither file.
- `RunActions` gains a synchronous first half: on touch-down it builds the event (id and `at` fixed there), folds it
  over the run's current local state **in memory**, and publishes that state to an `@Observable` overlay
  (`RunOverlayStore`, keyed by run id) before anything is awaited.
- Views read `overlay[run.id] ?? run`. The clock and the state change in the same run-loop turn as the touch.
- The write and the outbox follow, with the same id and `at`. When the observed `LocalRun` contains the event, the
  overlay entry is dropped. If the write fails, the overlay is dropped, the previous state returns, and a notice says
  the tap wasn't saved.
- The cooldown and the busy guard stay for the buttons, but they gate the write, not the display. The pad has no
  cooldown: it writes through `RunActions.pad` (§2.9).
- The pad and the timeline handles use the same path.

### 3.3 M2-3: the Live Activity

Built if `tap.activity` or `intent.activity` is over budget.

- In the app, the activity is updated from the overlay state in the same call as §3.2, not from the store's
  observation.
- A Live Activity or widget intent does, in order: fold locally, `Activity.update`, write and enqueue, and only then
  any network. It returns after the update and the write; the send is left to the background task.
- A push that arrives for a revision the device already shows changes nothing (`showsSame`), so there is no flicker.

### 3.4 M2-4: easing after a correction

Built only if `correction` shows changes above 100 ms in real use. Otherwise the issue is closed with the numbers.

- A correction of up to 2 s is slewed: the shown clock runs 10% fast or slow until it meets the true time. It never
  ticks backwards and never jumps.
- A correction above 2 s is applied at once, with the digits cross-fading.
- `RunClock` owns the rule; `RunClockTests` pins it with fixed instants.

## 4. Work breakdown

Seven streams. Each is one agent in one worktree, landing sub-PRs on `feat/run-epic`. Sizes as in the epic: S under a
day, M one to three days, L more.

### 4.1 The streams

| #   | Stream       | M-ids                                                                              | Issues                                                                                                                                                                                                                                                                                                                                                                                                                      | Depends on                                                                              | Size |
| --- | ------------ | ---------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------- | ---- |
| 1   | `wire`       | M6-3, M4-2, M5-1, M4-1, M6-1, M6-2 (the contract only)                             | [457](https://github.com/Richard-Lynch/quickr/issues/457), [452](https://github.com/Richard-Lynch/quickr/issues/452), [453](https://github.com/Richard-Lynch/quickr/issues/453), [451](https://github.com/Richard-Lynch/quickr/issues/451), [455](https://github.com/Richard-Lynch/quickr/issues/455), [456](https://github.com/Richard-Lynch/quickr/issues/456)                                                            | lap-move on `feat/run-epic` ([434](https://github.com/Richard-Lynch/quickr/issues/434)) | M    |
| 2   | `ports`      | the same, on iOS core and data, and the PWA's fold                                 | the same six                                                                                                                                                                                                                                                                                                                                                                                                                | 1 (the skeleton to start, the vectors to finish)                                        | M    |
| 3   | `stats`      | M5-1, M5-2, M6-1 (auto-end tick), M6-2 (stats)                                     | [453](https://github.com/Richard-Lynch/quickr/issues/453), [454](https://github.com/Richard-Lynch/quickr/issues/454), [455](https://github.com/Richard-Lynch/quickr/issues/455), [456](https://github.com/Richard-Lynch/quickr/issues/456)                                                                                                                                                                                  | 1 for the server half; 2 for the iOS half                                               | M    |
| 4   | `timeline`   | M3-1, M4-1, M4-2 (display), F18 on entries                                         | [448](https://github.com/Richard-Lynch/quickr/issues/448), [451](https://github.com/Richard-Lynch/quickr/issues/451), [452](https://github.com/Richard-Lynch/quickr/issues/452), [442](https://github.com/Richard-Lynch/quickr/issues/442)                                                                                                                                                                                  | 2's skeleton                                                                            | L    |
| 5   | `run-screen` | M3-3, M1-3, M1-5, M1-6, F18 live, F20, M6-1 and M6-2 (screens), M4-2 (the control) | [450](https://github.com/Richard-Lynch/quickr/issues/450), [439](https://github.com/Richard-Lynch/quickr/issues/439), [441](https://github.com/Richard-Lynch/quickr/issues/441), [442](https://github.com/Richard-Lynch/quickr/issues/442), [455](https://github.com/Richard-Lynch/quickr/issues/455), [456](https://github.com/Richard-Lynch/quickr/issues/456), [452](https://github.com/Richard-Lynch/quickr/issues/452) | 2's skeleton; 4's `TimelineBar` and `SwipeRow` signatures                               | L    |
| 6   | `hold-pad`   | M7-3 (with F19), M7-2                                                              | [459](https://github.com/Richard-Lynch/quickr/issues/459), [460](https://github.com/Richard-Lynch/quickr/issues/460)                                                                                                                                                                                                                                                                                                        | 2's skeleton; 5's `RunInputArea` slot                                                   | M    |
| 7   | `instant`    | M2-1 to M2-4                                                                       | [444](https://github.com/Richard-Lynch/quickr/issues/444), [445](https://github.com/Richard-Lynch/quickr/issues/445), [446](https://github.com/Richard-Lynch/quickr/issues/446), [447](https://github.com/Richard-Lynch/quickr/issues/447)                                                                                                                                                                                  | Nothing for M2-1; 2 for M2-2 and M2-3                                                   | M    |

Order: stream 1 opens with a **skeleton sub-PR** on day one (below). Streams 2 to 7 start as soon as it is merged.
Stream 7's M2-1 can start at once. Each sub-PR names its issue URLs and says "part of", not "closes": the issues
close when `feat/run-epic` reaches `main`.

### 4.2 Stream 1, `wire`

**Owns:** `shared/api-level.json` and its generated copies; `backend/app/schemas/api.py`, `schemas/questions.py`,
`services/run_fold.py`, `services/runs.py`, `services/entries.py` (the column and the write only), `models.py`, the
Alembic migration; `openapi.json`; the vector generators; `shared/fixtures/**`; `compat/supported-clients.json`;
`backend/tests/test_run_fold_v6.py`, `test_api_runs.py`, `test_request_goldens.py`, `test_client_versions.py`.

**Two sub-PRs, so the others can start fast:**

1. **Skeleton (S, day one).** The level bump, the schemas of §1.1 complete, the migration, the write path storing and
   echoing the new fields, `make api-level`, `make client`. The fold accepts the new events but gives them no effect
   yet. With it, in `ios/QuickrKit` only: the model fields and the stub functions listed below, compiling and
   returning today's behaviour. This is the only time stream 1 touches iOS.
2. **Fold v6 and vectors (M).** §1.2 to §1.6 in `run_fold.py`, every vector and fixture of §1.10, the request goldens.

**It must expose** (names are binding; streams 2 to 7 build against them):

| Layer                          | Symbol                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| ------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Python                         | `run_fold.Event.lap_type`, `.label`, `.kind`, `.excluded`, `.auto`; `Segment.excluded`; `OpenSegment.excluded`; `Mark(id, at, label, kind)`; `RunState.marks`; `Timing.marks`; `run_fold.cycles(segments, laps) -> list[Cycle]`; `run_fold.Event.gap`; `RunState.last_activity_at`; `Timing.auto_ended`; `run_fold.auto_end_at(state, timer) -> int \| None`                                                                                                                                                                      |
| Swift, `QuickrCore`            | `RunEventType.mark`, `.exclude`; `RunEvent.lapType`, `.label`, `.kind`, `.excluded`, `.auto`; `RunSegment.excluded`; `RunOpenSegment.excluded`; `RunMark`; `RunState.marks`; `Timing.marks`; `Entry.excluded`; `TopicTimer.LapType.targetMs`; `TopicTimer.autoEndMs`, `.runNoun`; `RunCycles.cycles(_:timer:) -> [RunCycle]`; `RunCycles.current(_ state: RunState, timer:) -> Int?`; `RunEvent.gap`, `.auto`; `RunState.lastActivityAt`; `Timing.autoEnded`; lap-move's window function extended to the start, the end and marks |
| Swift, `QuickrData.RunActions` | `lap(run:lapType:expect:)`; `mark(run:at:label:)`; `exclude(runId:topicId:target:excluded:)`; `reopen(runId:topicId:gap:)`; `pad(_:topic:run:) -> PadWriteResult` (§2.9); lap-move's `move` accepting the start, the terminal and a mark; `EntryActions.setExcluded(_:entryId:)`; `OutboxItem.needsLevel`; `prepare(_:run:lapType:) -> PreparedTap?` and `commit(_:)` (§3.2); `RunWrites.tap(..., id:at:)`; `RunOpenSegment.eventId`; `SyncStatus.serverSupports(level:)` for the online-only gates                               |

**Acceptance:**

- `make check` and the `compat gate` are green on the sub-PR.
- `backend/tests/test_run_fold_v6.py` has one test per vector name in §1.10, and `test_untyped_equals_v5` runs every
  v5 vector through v6 unchanged.
- `test_api_runs.py::test_level3_client_gets_426_for_typed_lap`, `::test_lap_type_unknown_key_is_422`,
  `::test_mark_late_merge_keeps_edited_false`, `::test_exclude_on_edited_run_is_void`,
  `::test_client_cannot_send_auto_stop` (422), `::test_reopen_gap_active_makes_no_pause`,
  `::test_reopen_gap_active_with_another_open_run_is_refused`,
  `::test_answers_notes_meta_survive_carry_on_restop_and_revert`, `::test_timing_carries_auto_ended`,
  `::test_move_stop_of_paused_run_moves_pause_end`, `::test_move_stop_beyond_seven_days_is_out_of_range`, `::test_move_start_updates_started_at`,
  `::test_move_stop_updates_captured_at`.
- `test_migrations.py` passes up and down.

### 4.3 Stream 2, `ports`

**Owns:** `ios/QuickrKit/Sources/QuickrCore/Runs/RunFold.swift`, `RunModels.swift`, `RunLapSums.swift`,
`TimingEdit.swift` and `TimingEdit+Nudge.swift` (the round trip, §1.2), `frontend/src/components/runs/timingEdit.ts`
(the same), new
`RunCycles.swift`; `QuickrData/Store/RunOverlay+Reopen.swift` (the entry-only Carry on); `QuickrData/API/**` (DTOs), `QuickrData/Outbox/**`,
`QuickrData/Session/RunWrites.swift`, `RunActions.swift` (the new functions only; stream 7 owns its touch path, in a
new file), `QuickrData/Entries/**` for `excluded`; `frontend/src/lib/runs/fold.ts`, `types.ts`, new `cycles.ts`,
`frontend/src/client/**`. Two agents may split it: 2a iOS, 2b PWA.

**Acceptance:**

- `RunFoldVectorTests` passes every v6 vector; new `RunCycleVectorTests`.
- `RunWritesTests.testTypedLapCarriesLapType`, `.testMarkIsQueued`, `.testExcludeWaitsForItsTarget`;
  `RunOutboxLevelTests.testLevel4ItemIsHeldWhileServerIsBehind`, `.testHeldItemBlocksLaterItemsOfItsRun`,
  `.testQueueDrainsWhenServerReportsLevel`.
- `RunMappingTests.testMissingExcludedAndMarksDecodeAsDefaults` (a level-3 server's response).
- `RunLapSumsTests.testExcludedLapIsLeftOut`.
- `RunLocalViewReopenTests.testEntryOnlyCarryOnSynthesisesNoGapPause`, `.testEntryOnlyResumeStillSynthesisesGapPause`;
  `RunPresentationTests.testAutoEndedRunIsResumableForSevenDays`, `.testManualStopKeepsFifteenMinuteRule`.
- The pad's writer (R7): `RunActionsTests.testPadSequenceInsideCooldownIsAllWritten` (lap, lap, lap within 300 ms,
  through the real writer: three outbox items, increasing stamps), `.testPadRemoveRightAfterItsLapIsWritten`,
  `.testPadDoesNotStartTheButtonCooldown`, `.testPadWriteFailureIsReported`;
  `RunOutboxTests.testPadRemoveWaitsForItsQueuedLap`.
- `TimingEditTests.testEditKeepsLapTypesAndExcluded`, `.testEditKeepsFieldsOfSegmentsItDoesNotTouch`; PWA
  `timingEdit.test.ts` "keeps lap_type and excluded through a save".
- `RunActionsTests.testPrepareThenCommitUsesOneIdAndStamp`; `ServerLevelGateTests.testBuilderFieldsDisabledWhileServerIsBehind`,
  `.testEditTimesDisabledForTypedRunWhileServerIsBehind`.
- PWA: `runFold.vectors.test.ts` on v6, `cycles.vectors.test.ts`, `types` decode test for an unknown `mark.kind`;
  `make check-frontend` green.
- `make ios-core-test` green.

### 4.4 Stream 3, `stats`

**Owns:** `backend/app/services/stats.py`, `timing_stats.py`, `timing.py`, `entries.py` (filters and export),
`scheduler.py` (the auto-end tick), `mcp_server.py`; `backend/tests/test_api_stats.py`, `test_api_timing.py`,
`test_mcp.py`, new `test_auto_end.py`; `ios/App/Stats/**`, `ios/QuickrKit/Sources/QuickrData/Stats/**`,
`ios/App/Entries/List/**`, `EntryDetailsSection.swift`.

**Acceptance:**

- `test_api_timing.py::test_excluded_entry_counts_but_feeds_no_summary`, `::test_excluded_lap_left_out_of_type`,
  `::test_counted_ms`, `::test_runs_met_uses_each_runs_version`.
- `test_api_stats.py::test_excluded_entry_left_out_of_numeric`; `test_api_entries.py::test_excluded_filter`.
- `test_auto_end.py` runs every case of `run-auto-end-vectors.json`, and: `::test_tick_stops_due_run_once`,
  `::test_tick_backdates_the_stop_to_the_due_instant`, `::test_any_lap_type_is_due`, `::test_paused_run_is_not_due`,
  `::test_auto_stop_excludes_stuck_lap_while_stopped`, `::test_reopened_run_gets_a_fresh_limit`,
  `::test_stuck_inhale_does_not_meet_target`, `::test_late_lap_after_auto_stop_leaves_new_run_alone`,
  `::test_late_tap_after_auto_stop_is_after_stop_then_applies_after_carry_on`.
- `test_mcp.py::test_run_action_mark_exclude_typed_lap`, `::test_update_entry_excluded`.
- iOS: `StatsChartVectorTests` (grains and quartiles); `StatsUITests.testRunsPerWeekChart`,
  `.testTrendPointsToggle`; `EntriesTests.testBadDataBadgeAndFilter`.

### 4.5 Stream 4, `timeline`

**Owns:** new `QuickrCore/Runs/RunTimeline.swift`, new `QuickrCore/Runs/RunRowActions.swift` (§2.6's table as a pure
function: a lap and an action in, the events to send and the resulting durations out); new
`QuickrUI/Components/TimelineBar.swift`, `TimelineHandles.swift`, `SwipeRow.swift`; the catalog entry;
`ios/App/Entries/EntryTimingSection.swift` (the embed, the handles, the row actions); `shared/themes.json`
`lap_palette` and its generator.

Its first commit holds the public signatures of `TimelineBar`, `SwipeRow` and `RunRowActions` with placeholder
bodies, so stream 5 can place them.

**Acceptance:**

- `RunTimelineTests`: `testSpansFromOpenRun`, `testSpansFromTiming`, `testCycleNumbers`, `testGapIsFixedWidth`,
  `testTinySpansCoalesce`, `testMarksSorted`, `testExcludedFlag`.
- `RunRowActionsTests`: `testRemoveToPrevious`, `testRemoveToNextSendsRemoveThenMove`,
  `testRemoveToNextUnavailableForLastLap`, `testPreviewDurations`.
- `TimelineLayoutTests`: `testFitScale`, `testFollowKeepsNowAt80Percent`, `testHandleClampsToWindow`.
- `TimelineUITests`: `testDragLapBoundaryOnEntry`, `testDragRunStart`, `testDragRunEnd`,
  `testHollowHandleWithoutEvents`, `testVoiceOverAdjustsBoundary`, `testUndoMove`, `testRemoveTimeToNextOnEntry`.
- `QuickrDesignTests.testLapPaletteContrast`.

### 4.6 Stream 5, `run-screen`

**Owns:** `ios/App/Runs/RunScreen.swift`, new `RunHeader.swift`, `RunControls.swift`, `RunViews.swift`,
`LapSumsRow.swift`, `LapTargets.swift` (its removal); `ios/App/Home/**`; `ios/Widgets/RunActivityWidget.swift`,
`TopicWidget.swift`; `QuickrCore/Runs/RunActivity*.swift` (`lap_index`, `cycle`); the timer builder under
`ios/App/Topics/**`; `docs/specs/active-surfaces.md` §2.1 and §3.

It creates `RunInputArea.swift` as an empty slot in its first commit and hands the file to stream 6.

**Acceptance:**

- `RunUITests.testStateTimelineInputAndSumsFitAboveTheFold`, `.testSwipeRemovesLiveLapAndUndoRestoresIt`,
  `.testMarkButtonAddsMark`, `.testSelectedLapHighlightsInTableAndTimeline`, `.testRowActionRemoveTimeToNextLive`,
  `.testCycleNumberInStateLineAndTableHeaders`.
- `RunUITests+Bowls`: `testSameBowlReopens`, `testNewBowlStarts`, `testAutoEndShowsBannerWithCarryOn`,
  `testCarryOnAfterAutoEndLosesNoTime` (the lap's start and the total are what they would be with no stop),
  `testCarryOnIsOneTapFromHomeTile`, `testAutoEndedEntryShowsStuckLapAsBadData`;
  `TileUITests+Resume.testCarryOnOnHomeTileMoreThan15MinutesAfterAutoEnd`,
  `.testNoCarryOnWhileAnotherRunOfTheTopicIsOpen`.
- `RunUITests+Sums.testTargetComesFromTimer`; `LapTargetMigrationTests.testLocalTargetMovesToTimerOnce`.
- `HomeTests.testSearchIsAboveActiveNow`, `.testEmptyDueNowIsHidden`.
- `ActiveCardUITests.testCardShowsColouredStateCycleAndCompactTimeline`; `LiveActivityVectorTests` with `lap_index`
  and `cycle`.
- `BuilderUITests.testTimerNounAutoEndAndTarget`.

### 4.7 Stream 6, `hold-pad`

**Owns:** `ios/App/Runs/HoldPad.swift`, `RunInputArea.swift`, new `RhythmTrack.swift`, new
`QuickrCore/Runs/HoldPadModel.swift` (the gesture's state machine, pure: touch samples in, stages and events out).

**Acceptance:**

- `HoldPadModelTests`: `testPressOpensFirstType`, `testLiftFromInhaleSendsOnlyRest`,
  `testTwoCrossingsSendHoldThenExhale`, `testAnyDirectionOpensNextStage`, `testCrossingAtLastMiddleStageDoesNothing`,
  `testQuickDoubleCrossingRecordsShortLap`,
  `testSlowDriftNeeds64Points`, `testFlickSwapsAt28Points`, `testRingRecentresAfterASwap`,
  `testLiftWritesRestAtTheLiftInstant`, `testRepressInsideGraceWindowRemovesRestAndResumesSameStage`,
  `testRepressAfterFiveSecondsStartsNewCycle`, `testWindowEndsWhenAppLeavesForeground`,
  `testNewInhaleButtonEndsTheWindow`, `testSecondLiftGetsItsOwnWindow`, `testCancelledTouchIsALift`,
  `testStageMapForTwoToFiveTypes`.
- `RunUITests+Pad`: `testOnePressRecordsACycleWithNoFillerLaps`, `testTwoQuickSlidesAndALiftAreAllRecorded` (through
  the app's real writer, all inside 450 ms), `testRepressInsideGraceWindowLeavesOneUnbrokenLapAndNoRest` (the
  named test for O4: lift from Hold, press again after two seconds; the table shows one Hold whose time includes the
  two seconds, no Rest row and no pause), `testGraceWindowExpiryKeepsRestFromTheLiftInstant`,
  `testCountdownRingShowsDuringTheWindow`, `testUndoChipAfterAWrongSlide`, `testInputModeIsRemembered`,
  `testVoiceOverActionsSendTypedLaps`, `testPadShrinksToRingOnPress`.
- The rhythm track: `RunUITests+Pad.testRhythmTrackOnlyWithDebugSetting`.

### 4.8 Stream 7, `instant`

**Owns:** new `QuickrData/Session/RunLatency.swift`, new `RunOverlayStore.swift`, new `RunActions+Touch.swift`,
`RunTicker.swift`, `QuickrCore/Runs/RunClock.swift`, `QuickrData/LiveActivity/**`, `ios/App/LiveActivity/**`,
`ios/App/Intents/**`, the Debug latency screen, new `ios/UITests/PerfRunTapUITests.swift`.

**Acceptance:**

- M2-1: `RunLatencyTests.testIntervalsRecorded`; `PerfRunTapUITests.testTapToFrame` reports a number; the sub-PR's
  description holds the measured-against-budget table from the simulator, and the owner's device numbers are added to
  https://github.com/Richard-Lynch/quickr/issues/444.
- M2-2: `RunOverlayStoreTests.testStateChangesBeforeTheWrite`, `.testFailedWriteRestoresState`,
  `.testOverlayDropsWhenTheStoreCatchesUp`.
- M2-3: `RunActivityCenterTests.testActivityUpdatedBeforeEnqueue`; `RunIntentHandlerTests.testIntentUpdatesThenWrites`.
- M2-4: `RunClockTests.testSmallCorrectionSlews`, `.testNeverTicksBackwards`, `.testLargeCorrectionJumps`.

### 4.9 Shared files, and who wins

| File                                | Owner                                       | Others                                                                                |
| ----------------------------------- | ------------------------------------------- | ------------------------------------------------------------------------------------- |
| `RunScreen.swift`                   | 5                                           | 4 and 6 are placed by 5 through `TimelineBar` and `RunInputArea`; they don't edit it. |
| `RunActions.swift`                  | 2                                           | 7 adds `RunActions+Touch.swift`; 6 calls, doesn't edit.                               |
| `EntryTimingSection.swift`          | 4                                           | 3 owns `EntryDetailsSection.swift` for the entry toggle.                              |
| `entries.py`                        | 1 (column, write), then 3 (filters, export) | 3 starts after 1's skeleton.                                                          |
| `shared/fixtures/**`                | 1                                           | 3 adds stats vectors through the generators, in its own files.                        |
| `RunActivity*.swift`                | 5                                           | 7 reads the content state, doesn't change its shape.                                  |
| `project.yml`, the Xcode file lists | Whoever adds a file                         | Regenerate with `make ios-gen`; never hand-merge.                                     |

### 4.10 Too large or too vague, and the cut

| Item                        | Problem                                                                             | The cut in this pass                                                                                      |
| --------------------------- | ----------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| M7-2 rhythm view            | No input, no meaning agreed                                                         | §2.10: a debug-only track from the finger's position, nothing stored.                                     |
| M6-1 bowls inside a run     | A second grouping level, with its own events, sums, stats and screens               | A bowl is a run (D1). `mark.kind` is left open so a boundary can come later without a bump.               |
| M2-2 to M2-4                | The fix depends on numbers nobody has                                               | Each is built only if M2-1 shows its budget broken; otherwise closed with the measurement.                |
| M3-1 in the Live Activity   | Space, and a content-state change                                                   | Not in this pass. The state colour and the cycle number are.                                              |
| M4-2 labels                 | Rename needs an edit event                                                          | A label at creation only; remove and re-add to change it.                                                 |
| M5-1 free tags              | Open-ended                                                                          | One flag, `excluded`.                                                                                     |
| F18 split a closed lap live | Needs an insert event that shifts every later `seg` (lap-move.md §3.1 explains why) | Live: "Lap at…" on the open lap only. Closed laps: Edit times after the stop.                             |
| The timeline's zoom         | Pinch plus follow plus handles is the riskiest gesture mix                          | If it isn't solid by the stream's last day, `regular` ships with follow only, and zoom stays in `editor`. |

## 5. Test and proof plan

**Unit and vector tests** are named per stream in §4. The rule: every fold rule in §1 has a vector, and Python, Swift
and TypeScript all run it.

**UI tests and screenshots.** Each item is proved by a named UI test and by screenshots attached to its sub-PR, taken
by the test on iPhone 16 Pro Max in light and dark:

| Item       | UI test                                                                                                                       | Screenshots                                                                                                         |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| M3-3       | `RunUITests.testStateTimelineInputAndSumsFitAboveTheFold`                                                                     | Run screen at lap 1 and at lap 30; the largest accessibility text size                                              |
| M3-1       | `TimelineUITests`                                                                                                             | The bar in `compact`, `regular`, `editor`; a run with a pause, a gap, marks, an excluded lap; a 200-lap run         |
| M4-1       | `TimelineUITests.testDragLapBoundaryOnEntry`, `.testDragRunStart`, `.testDragRunEnd`                                          | Mid-drag with the loupe; a handle stopped at its window; a hollow handle                                            |
| M4-2       | `RunUITests.testMarkButtonAddsMark`                                                                                           | A mark on the bar and in the table; the "Mark at…" sheet                                                            |
| M1-3, F20  | `ActiveCardUITests.testCardShowsColouredStateCycleAndCompactTimeline`, `RunUITests.testCycleNumberInStateLineAndTableHeaders` | Run screen, card, Lock Screen and Dynamic Island in each of the four Smoke states, and paused                       |
| M1-5       | `HomeTests.testSearchIsAboveActiveNow`                                                                                        | Home with two active runs                                                                                           |
| M1-6, F18  | `RunUITests.testSwipeRemovesLiveLapAndUndoRestoresIt`, `.testRowActionRemoveTimeToNextLive`                                   | A half-swiped row; the Undo toast; the row actions with their time previews                                         |
| M5-1       | `EntriesTests.testBadDataBadgeAndFilter`                                                                                      | A flagged entry, a flagged lap, the filter                                                                          |
| M5-2       | `StatsUITests.testRunsPerWeekChart`, `.testTrendPointsToggle`                                                                 | Each grain; the trend with and without points                                                                       |
| M6-1, M6-2 | `RunUITests+Bowls`, `RunUITests+Sums.testTargetComesFromTimer`                                                                | The same/new choice; the auto-end notice; a target reached; the builder fields                                      |
| M7-3, F19  | `RunUITests+Pad`                                                                                                              | The pad at rest, shrunk to the ring, in each stage, the grace countdown at 1 s and 4 s, the Undo chip, Buttons mode |
| M7-2       | `RunUITests+Pad.testRhythmTrackOnlyWithDebugSetting`                                                                          | The track                                                                                                           |
| M2         | `PerfRunTapUITests`                                                                                                           | The Debug latency screen                                                                                            |

**Gates.** Each sub-PR: `make check`, the `ios gate`, the `compat gate`. The integration PR to `main`: the same,
plus one independent review with no open P0 or P1.

**Device checks the owner makes** (not automatable): the pad's feel and haptics over five real cycles; twenty Lock
Screen taps for M2-1; one bowl left to auto-end and carried on, checking no time is lost; one offline bowl synced later.

## 6. Release and deploy order

A level bump, so the app goes first (the `client-versions` skill).

1. Every sub-PR is merged to `feat/run-epic`. `main` is merged into it by a sync branch, keeping the higher level and
   the union of `supported-clients.json`; the integration branch is fast-forwarded, not squashed.
2. The one PR `feat/run-epic` → `main` is green and reviewed, then merged.
3. A `v*` tag is cut from `main`. It publishes both images and uploads the TestFlight build.
4. The TestFlight bot's `compat/testflight-<build>` PR is given an empty commit, waits for green and is merged.
5. **The owner installs the build.** Until step 6 the app runs against the older server: it works, and holds its
   level-4 items with "Waiting for the server update" (§1.9). This is the state to try briefly before going on.
6. The server, in the IaaC repo: a pre-deploy dump, then the **frontend image first**, then the backend (it runs the
   migration and raises the minimum). An open PWA tab reloads onto the new bundle.
7. The app's queue drains. Check: a typed lap, a mark and a flagged lap from before step 6 are on the server.
8. Smoke is set up once, through the API: the noun "Bowl" and `auto_end_ms` 300000 (the owner's five minutes, on).
   The owner confirms the Inhale target that the migration moved onto the timer.

Rollback: before step 6, nothing on the server has changed. After step 6 there is **no rollback of the backend image
once any level-4 data is stored**: a level-4 event, an entry with `excluded`, an edited timing with the new fields, or
a topic version whose timer has `auto_end_ms`, `run_noun` or `target_ms` (the older server parses stored timers
strictly and would fail on it). In practice that is minutes after step 6, when the queue drains. So after step 6: fix
forward, or restore the pre-deploy dump and accept losing what came after it.

## 7. Decisions made here

The owner can overrule any of these.

| #   | Decision                                                                                                                                                                                                                                                                                                          | Reason                                                                                                                                                               |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| D1  | A bowl is one run. Auto-end stops the run; "same bowl" is reopen; "new bowl" is start. **Confirmed by the owner (O1).**                                                                                                                                                                                           | It meets every ask of F13 with one timer field and no new grouping level, and it is what the per-run target already assumes.                                         |
| D2  | A cycle is derived (it starts at each lap of the first type), never stored.                                                                                                                                                                                                                                       | No event can disagree with it, and old runs get cycles for free.                                                                                                     |
| D3  | An unnamed lap takes the type after the previous lap's type; labels count laps of the same type.                                                                                                                                                                                                                  | Identical to today for untyped runs, and stable when laps are named or removed.                                                                                      |
| D4  | Per-lap bad data is a run event (`exclude`); per-entry is an entry field.                                                                                                                                                                                                                                         | A late merge re-projects the timing from events, so a field on the timing would be lost.                                                                             |
| D5  | An excluded entry or lap is still counted, and its time stays in the run's total; it leaves every average, sum and target.                                                                                                                                                                                        | "Out of metrics, still counted as sessions."                                                                                                                         |
| D6  | An excluded entry is left out of question stats too, not only timing.                                                                                                                                                                                                                                             | One meaning of "bad data" everywhere.                                                                                                                                |
| D7  | While an automatic end stands, the stuck lap is bad data (derived, not an event). Resuming clears it.                                                                                                                                                                                                             | Five forgotten minutes shouldn't move an average or meet a target; a resumed lap is real again (O2).                                                                 |
| D8  | Auto-end applies to any open stage, never while paused; a resumed run gets a fresh limit. **The owner's rule (O2).**                                                                                                                                                                                              | "Stuck on any stage"; Pause is deliberate.                                                                                                                           |
| D9  | Only the server sends an automatic stop, as an ordinary stop with `auto: true`. Clients never do. This **deletes** the earlier draft's derived id, the stop's `target`, the conditional stop and the client-side sender.                                                                                          | The owner's need is "it stops by itself". One sender with the authoritative fold needs no dedupe and no validation (R1, R6).                                         |
| D10 | Start and end become move targets in the fold.                                                                                                                                                                                                                                                                    | The owner asked for start and end handles; Edit times is online-only and marks the run edited.                                                                       |
| D11 | Marks have an optional label, no rename, and an open `kind`.                                                                                                                                                                                                                                                      | Smallest useful marker; room for bowl boundaries later.                                                                                                              |
| D12 | Lap colours come from the type's position and a shared palette; no colour on the wire.                                                                                                                                                                                                                            | Nothing to configure, same on both clients.                                                                                                                          |
| D13 | The target is `LapType.target_ms`, per run; the on-device targets migrate automatically.                                                                                                                                                                                                                          | The owner has one target and one device; a prompt adds nothing.                                                                                                      |
| D14 | While the server is behind, level-4 items wait in the queue.                                                                                                                                                                                                                                                      | The app ships before the server; waiting loses nothing, and a fallback path would be code used for an hour.                                                          |
| D15 | Pad stages map by position and only move forward; the lift names the last type. The lift's Rest is written at once and removed by a re-press inside 5 s (O4); a wrong slide has a 5 s Undo chip. Both are a `remove`.                                                                                             | No new wire; correct when the app dies inside the window; other surfaces are never five seconds late.                                                                |
| D16 | "Same bowl or new bowl" is two buttons, never a dialog; the pad's first press is always a new bowl.                                                                                                                                                                                                               | A dialog would sit between the finger and the first Inhale.                                                                                                          |
| D17 | Chart buckets are ISO weeks in the device's time zone; spread is the quartile band.                                                                                                                                                                                                                               | One rule both clients can pin with vectors.                                                                                                                          |
| D18 | M2-2 to M2-4 are built only if M2-1 shows the budget broken.                                                                                                                                                                                                                                                      | The epic says measure first.                                                                                                                                         |
| D19 | The rhythm view is a debug-only prototype with nothing stored.                                                                                                                                                                                                                                                    | §4.10.                                                                                                                                                               |
| D20 | The PWA gets the fold port and types in this PR, and no screens.                                                                                                                                                                                                                                                  | The web minimum rises with the level.                                                                                                                                |
| D21 | The cycle number replaces the lap's ordinal in the state line, and the lap table is grouped by cycle.                                                                                                                                                                                                             | F20: visible, and part of the layout. For Smoke the two numbers are the same thing.                                                                                  |
| D22 | The pad is a circle that shrinks to a ring; the swap distance runs from 64 pt (slow) to 28 pt (a flick). Any direction opens the next stage. **The owner's rule (O3).**                                                                                                                                           | F19.                                                                                                                                                                 |
| D23 | "Give the time to the next lap" is a remove followed by a move, not a new event.                                                                                                                                                                                                                                  | F18 with no wire; a half-applied pair is still a valid run.                                                                                                          |
| D24 | Carry on is `reopen` with `gap: "active"`: no gap pause, the lap runs on from its original start. Nothing reopens a run by itself; a late tap after an automatic stop is handled as after a manual stop. This **deletes** the earlier draft's "undoes the stop as if it never was" rule and the entry withdrawal. | The coordinator's reading of "without losing any time" (O2), with one flag on an existing event (R2, R3, R4). The other reading is the same button without the flag. |
| D25 | Auto-end has no server default. It is off unless a timer sets it; Smoke is set to 5:00 at release.                                                                                                                                                                                                                | A default would start stopping other topics' runs unasked.                                                                                                           |
| D27 | Carry on is offered for seven days from the run's start on the tile, the run screen and the entry; `Timing.auto_ended` lets an entry-only device offer it.                                                                                                                                                        | R5, R8: the 15-minute rule is for stops the owner made.                                                                                                              |
| D28 | The pad writes through its own serialised path with no cooldown (`RunActions.pad`).                                                                                                                                                                                                                               | R7: gestures are deliberate and closer together than button taps.                                                                                                    |
| D26 | During the lift's grace window every surface but the pad shows Rest; a press inside the window always resumes, and a "New Inhale" button starts a new cycle early.                                                                                                                                                | Surfaces show what is recorded; the owner asked for re-press to mean resume.                                                                                         |

## 8. Owner decisions (2026-12-30)

The three questions this spec asked, as the owner answered them, and one requirement added the same day. No question
is open.

| #   | Question or note                             | The owner's answer                                                                                                                                    | What it changed                                                                                                                                                                   |
| --- | -------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| O1  | Is one saved session always one bowl?        | Yes: one session is one bowl.                                                                                                                         | Nothing; D1 stands. No bowl boundary inside a run.                                                                                                                                |
| O2  | How long a stretch means "I forgot to stop"? | "Stuck on ANY stage for more than 5 minutes is an 'I forgot' and should trigger a stop, as long as I can resume it easily (without losing any time)." | §1.6: every stage, not only Rest; 5:00, on for Smoke; a resume that undoes the stop whole (D24, the coordinator's reading). §2.7: the Carry on banner. D7, D8, D25.               |
| O3  | Should the pad's slide direction matter?     | "Any direction = next stage."                                                                                                                         | §2.9: no left and right; the lift names Rest; a quick double slide may record a short lap, which the owner accepts. D22.                                                          |
| O4  | A debounce on the lift                       | "If it's lifted for less than 5 seconds (visual animation?) I should be able to re-press to resume the same sub-lap I'd lifted from with no pause."   | §2.9: the 5-second grace window with a countdown ring; Rest is written at the lift and removed by a re-press. It replaces the one-second regrab and the Undo Rest chip. D15, D26. |

## 9. Review resolution (Codex, one round, 2026-12-30)

Eleven findings, all P0 or P1, all fixed in place. No second round was run.

| Finding                                                                                         | Fix                                                         |
| ----------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| The typing rule left out timers with no lap types                                               | §1.2 rule 0                                                 |
| Moving the stop of a run stopped while paused had no pause rule; a moved stop could pass 7 days | §1.5                                                        |
| A stale automatic stop could cut off real activity (P0)                                         | §1.6: the stop names its opener and is judged on every fold |
| The automatic stop's id repeated after a reopen                                                 | §1.6: the id counts reopens, and the limit re-arms          |
| The target migration deleted the local copy before the server had it (P0)                       | §1.7                                                        |
| The PWA's and iOS's Edit times would drop lap names and flags (P0)                              | §1.2, §1.9, stream 2                                        |
| Topic versions and Edit times aren't queued, so the queue rule didn't cover them                | §1.9: gated while the server is behind                      |
| Rollback was unsafe once a level-4 timer was stored                                             | §6                                                          |
| The timeline's factories had no run id or open-segment opener                                   | §1.1, §2.2                                                  |
| Stream 7 couldn't reach `RunActions`' private writer or fix the event id                        | §3.2, §4.2: `prepare` and `commit`                          |

### Second round (Codex, on the owner-decisions commit, 2026-12-30)

Seven P1 and one P2. All resolved, mostly by making auto-end simpler (D9, D24). This was the last spec round.

| Finding                                       | Resolution                                               |
| --------------------------------------------- | -------------------------------------------------------- |
| R1 to R6, R8 (auto-end)                       | §1.6, the point-by-point table; D9, D24, D27             |
| R7 (the pad's writes and the button cooldown) | §2.9 "The pad's write path"; D28; tests in §4.3 and §4.7 |
