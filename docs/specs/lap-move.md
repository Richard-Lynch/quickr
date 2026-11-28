# Spec: moving lap and pause boundaries (live and after the run)

**Status:** draft (revision 1, 2026-11-28). **Applies to:** the backend, the
PWA, the iOS app and the MCP server. **Builds on:** [timers.md](timers.md) (v1:
§3.8 Edit times, §4 the fold, §5.1 stamping), [timers2.md](timers2.md) (fold v4:
§3.4 replay, §3.5 the `seg` guard and ghosts, §3.6 late merges, §5.5 the outbox,
§8 Live Activity, §9 alerts), [active-surfaces.md](active-surfaces.md) (run
screen and panel), [content-display.md](content-display.md) §3.2 (entry detail,
Remove) and [client-versions.md](client-versions.md) (API levels). Where this
spec is silent, those hold.

**Normative language.** **MUST**, **MUST NOT**, **SHOULD** and **MAY** follow
RFC 2119. **[server]**, **[ios]** and **[pwa]** mark where a rule applies.

## Purpose

The user's words (2026-11-28):

> "It would be great to be able to actually move the lap points any amount
> forward or back, both during a live session (e.g. I forgot to press lap but I
> know it was about 30 s ago) or post hoc."

There are two jobs here:

1. **Live, a boundary that was never tapped.** "I forgot to press Lap 30 s ago."
   This is a new boundary at an earlier instant.
2. **Live or after the run, a boundary that exists but is in the wrong place.**
   "I pressed Lap late" or "Run 2 really started at 14:02". This moves an
   existing boundary.

The spec solves job 1 with **"Lap at…"**, a lap tap with a chosen earlier `at`.
It needs **no wire change and no API level bump** (Phase A, §2). It solves job 2
with a new event, **`move(target, to)`**. That needs `api_level 3` (Phase B,
§3). The recommendation is **both, in that order** (option (c)).

## Glossary

| Term                  | Meaning                                                                                                                                                                     |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Boundary**          | An instant that splits a run's time: a segment boundary (the `next` or `lap` event that opened a segment) or a pause edge (a `pause` event's `at`, or its `resume`'s `at`). |
| **Backdated tap**     | A `lap`, `next` or `pause` whose `at` is an instant the user chose, earlier than now, instead of the stamp of the tap (§2).                                                 |
| **Floor**             | The earliest `at` a backdated tap may carry on this device: just after the latest event that a tap at an earlier instant could conflict with (§2.2).                        |
| **Move**              | The event `move(target, to)`: it retimes the boundary that `target` names to the instant `to` (§3).                                                                         |
| **Window**            | The open interval a move's `to` must lie in: strictly between the boundary's neighbours in the folded run, and never after the move's own `at` (§3.3).                      |
| **Adjust-time sheet** | The one UI component both phases share: a time readout, step chips, a fine stepper and a scrubber over the allowed range, with a confirm button (§4.1).                     |

## 1. Today (origin/main at `ec86b5fd`, v0.4.1)

### 1.1 Edit times: where it is, and what it can't do

| Question         | iOS                                                                                                                                                                                                                                             | PWA                                                                                                                                                |
| ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Where is it?     | The entry's edit screen (history → entry), in the timing card, as a small secondary button under the rows and skipped steps: `EntryTimingSection.swift:110`, id `entry.timing.edit`. The sheet is `TimingEditorSheet.swift`.                    | The entry edit page (`EntryEditPage.tsx:131`, `TimingSection.tsx:345-352`), a button "Edit times" under the rows; the sheet is `TimingEditor.tsx`. |
| Discoverable?    | Weakly. It sits at the bottom of the timing card, below every row and the skipped list, so a long run pushes it off screen. Nothing on the run screen, the tile or the "Saved" toast leads there. The rows themselves aren't tappable for time. | The same: a plain button under the rows. The sheet's description warns that later taps are ignored after saving; iOS has no such warning.          |
| Open (live) run? | **No.** An open run has no entry, so there is no edit screen. The spec says so: "Only stopped runs can be edited. An open run's times are corrected by stopping it and editing the entry" (timers.md §3.8).                                     | **No**, for the same reason.                                                                                                                       |
| Offline?         | **No.** "Edit times once this run has synced." when the entry is local-only or there's no writer (`EditModel.swift:304-313`). `PATCH` is online-only (`TopicWrites.swift:230-241`).                                                             | **No.** `useUpdateEntry` is online, like every PWA entry edit.                                                                                     |
| Cost of using it | The save sets `timing.edited` and `runs.edited` (timers.md §3.8). From then on **Resume run and Remove disappear** for that entry, and every later tap from another device is void `run_edited` (timers2.md §3.6). It is the "big hammer".      | The same.                                                                                                                                          |
| Granularity      | Every boundary is a time field with seconds. Moving one lap by 30 s means finding its row, opening the field and typing a clock time.                                                                                                           | The same.                                                                                                                                          |

### 1.2 Remove

`remove(target)` voids a lap boundary (the lap joins the previous segment) or a
pause (timers2.md §3.4). It works offline and keeps `edited` false, so Resume
still works. **It is offered only on the entry detail, after the run has
stopped** (content-display.md §3.2). The live table has no row actions
(active-surfaces.md §2.1: "The table contains **no buttons**"), and `remove` is
not a `RunAction` kind (active-surfaces.md, review K-S3). So, live:

- **A forgotten lap can't be added afterwards.** The only way is to stop, open
  the entry, Edit times, add a segment by hand, and lose Resume.
- **A lap can't be moved, or even removed, while the run is open.** "Remove and
  re-tap" isn't possible live either: Remove is not on the run screen, and a
  re-tap lands at _now_.

### 1.3 What the code already allows (and why Phase A is cheap)

- **The server takes any `at`** within `2000-01-01 ≤ at ≤ server_now + 24 h`
  (`RunEventIn.at`, `check_captured_at`; timers.md §5). Nothing compares a tap's
  `at` with the run's latest event. The fold sorts taps by `at` (timers2.md
  §3.4, pass 2), so **a lap with an earlier `at` already lands in the right
  place**, provided its `seg` matches the segment open at that instant.
- **The MCP `run_action` already takes `at`** (`mcp_server.py:429-433`). An
  agent can already backdate a lap; only the two apps can't.
- **The clients forbid it on purpose.** Every run event is stamped
  `max(device_now + offset, latest + 1 ms)` (timers.md §5.1(4);
  `RunClock.stamp`, `clock.ts` `stampRunEvent`). That is the one rule Phase A
  relaxes, for explicit backdated taps only.

## 2. Phase A: "Lap at…" (backdated taps, no wire change)

### 2.1 Semantics

A backdated tap is an ordinary `lap`, `next` or `pause` event whose `at` is the
chosen instant. The server, the fold, the vectors' generator and every v0.4.x
client handle it **unchanged**: they already order taps by `at`. Nothing new
travels on the wire, so **no API level bump** (client-versions.md §2: "Additive
changes bump nothing", and this isn't even additive).

| Tap           | Offered when                              | Effect                                                                                                                                |
| ------------- | ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| **Lap at…**   | Lap is offered now (primary or secondary) | A `lap` at `t`: the open segment closes at `t` and the new lap's clock starts at `t` (it already shows "0:30" when the sheet closes). |
| **Next at…**  | Next is offered now (a step is open)      | A `next` at `t`, as above, opening the next step.                                                                                     |
| **Pause at…** | The run is running (not paused)           | A `pause` at `t`: the run is paused from `t`. Its later `resume` names it as usual.                                                   |

"Stop at…" is **out of scope** (open question Q3): a backdated stop is also free
on the wire, but it voids this device's own taps after `t` (`after_stop`, with
notices) and moves the entry's `captured_at`, which needs its own review.

### 2.2 The floor [ios] [pwa]

A backdated `at` MUST be later than the **floor**, so that no event the user has
already made changes meaning. With `L` the run's events in the local view
(server events and queued ones, whatever their effect):

```
floor(lap | next) = max(at of every start, next, lap, skip, reopen in L,
                        at of every remove in L whose target is a lap or next or isn't in L)
floor(pause)      = max(at of every start, pause, resume, reopen in L,
                        at of every remove in L whose target is a pause, a reopened stop, or isn't in L)
allowed range     = [floor + 1 ms, now]          (now = the stamp a plain tap would get)
```

Why each term is there:

- **`next`, `lap`, `skip`.** A lap before one of these would change the `seg`
  that event was checked against, and void it `stale` (a lap before a `skip`
  makes the skip stale). After the latest of them, the open segment is the same
  at `t` as now, so `seg = open.index` is right.
- **`remove` of a lap.** A removed lap is a **ghost** for taps between it and
  its removal (timers2.md §3.5). A backdated tap inside that window would have
  to count the ghost; keeping `t` after the remove keeps `seg = open.index`
  right without exposing ghost maths to the UI.
- **`reopen`.** Before a reopen the run was stopped; a lap in the gap would land
  in stopped time (the fold allows it, the user wouldn't mean it).
- **`pause`, `resume`.** A pause before the latest resume would be
  `already_paused` or never be ended. A **lap** may cross pauses freely ("taps
  while paused are allowed", timers.md §4.2), so pauses are not in the lap
  floor.
- **`start`.** Nothing before the run.

The floor is computed **per platform by one pure function** (QuickrCore
`RunClock.backdateFloor(kind:events:)`, PWA `clock.ts` `backdateFloor`), pinned
by a new vector file (§5.1). The sheet's range is computed when it opens and
**re-checked on confirm** against the view at that moment (another device's tap
may have arrived); if `t ≤ floor` then, the sheet shows "Something changed on
this run. Pick the time again." and stays open with the range updated.

### 2.3 Stamping [ios] [pwa]

timers.md §5.1(4) is amended:

> 4. **Monotonic per device**, except backdated taps. … A **backdated tap**
>    (lap-move.md §2) is stamped at the chosen instant `t`, which MUST satisfy
>    `floor < t ≤ now`. Its `seg` is the open segment's index in the local view.
>    The next ordinary tap is still stamped after the latest `at` in the view,
>    which the backdated tap never raises.

`RunWrites.tap` (iOS) and `useRunActions.tap` (PWA) gain an optional `at`
parameter. When it is set, the writer skips `stamp`/`stampRunEvent`, asserts the
range, and enqueues as usual. Everything else (outbox ordering, the 450 ms
cooldown, the optimistic local view) is unchanged.

### 2.4 Interactions

| Concern                                 | Behaviour                                                                                                                                                                                                                                                                                                                                                      |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`seg` and ghosts**                    | Covered by the floor (§2.2). The tap's `seg` is `open.index`.                                                                                                                                                                                                                                                                                                  |
| **Typed laps (run/rest)**               | Unchanged: the backdated lap is the next lap in order, so it takes the type `next_lap_type` shows (timers2.md §3.2). The sheet's title says which: "Start Rest 2 at…".                                                                                                                                                                                         |
| **Alerts [ios]**                        | The scheduler re-plans on the local-run change (timers2.md §9.1). The new segment's alerts are measured from `t`. **An alert whose instant is now in the past is not scheduled and not fired** (the existing rule: no catch-up burst). The closed segment's pending alerts are cancelled, as for any lap.                                                      |
| **Alerts [pwa]**                        | `nextAlert` recomputes on the change; past instants are skipped (alerts.ts already drops alerts more than 30 s late, timers2.md §9.2). The fired record is keyed by `(run, seg, key)`, so nothing re-fires.                                                                                                                                                    |
| **Live Activity**                       | Unchanged mechanism: the app updates its own activity from the local view after the tap, and the server's push for the lap computes `seg_started_at = t` and `alert_at` from the fold. No content-state change, so `CONTENT_STATE_VERSION` stays 1. The lock-screen segment timer jumps to 0:30 at once.                                                       |
| **Multi-device**                        | A tap from another device between `t` and now, unknown here at confirm time, makes the fold resolve the pair as two double taps do today: the earlier by `at` applies, the later is `stale` (silent). Rare; same class as timers.md §4.2 "stale makes double taps safe".                                                                                       |
| **Offline outbox**                      | Unchanged. The backdated tap is a normal `run.event` item; it waits for the run's start and for a pending reopen (timers2.md §5.5). Arrival order differs from time order, which the fold already handles.                                                                                                                                                     |
| **v0.4.x clients**                      | They decode and fold it like any tap. A device on v0.4.1 watching the same run sees the lap at `t`.                                                                                                                                                                                                                                                            |
| **Widgets, Controls, Siri, LA buttons** | Not offered: these are one-tap surfaces. "Lap at…" lives in the app only.                                                                                                                                                                                                                                                                                      |
| **MCP**                                 | `run_action` already takes `at`. Its description gains one sentence: "`at` may be earlier than now for lap, next and pause; it must be after the run's latest lap, next or skip (pause: latest pause or resume), else the tap is void `stale`." The tool computes `seg` from the open segment, which is right above the floor. No code change beyond the text. |

## 3. Phase B: `move(target, to)` (api_level 3)

### 3.1 Why a new event (and not remove + re-tap, or Edit times)

- **Remove + a backdated lap** can only move the **last** boundary: a remove
  makes the boundary a ghost, and a new lap inside the ghost window shifts the
  expected `seg` of every later tap, so later laps go `stale`. It is also two
  events that can half-apply (the remove lands, the lap is stale). Rejected.
- **Edit times** works only after the stop, only online, and marks the run
  edited (no Resume, no late merges). It stays for structural edits (§4.3).
- A **move** keeps the boundary's identity (its id, its position in the order,
  its lap type and label), works live and offline, and on a stopped run is a
  late merge that keeps `edited` false, like `remove`.

### 3.2 Wire [server]

```
RunEventType   += "move"
RunEventIn.to:  AwareDatetime | null   // move only (required): the boundary's new instant.
                                       // check_captured_at bounds; truncated to ms like `at`.
RunEventIn.target                       // move (required): a next, lap, pause or resume event of this run
RunEventOut.to: datetime | null         // echoed; null for every other type
VoidReason     += "out_of_range"        // a move whose `to` is outside its window (§3.3)
```

- `at` is the move's own stamp (the tap that made it), stamped like any event
  (monotonic per device, timers.md §5.1). `to` is the boundary's new time.
- Storage: `run_events.to_at timestamptz NULL` (Alembic migration, down the
  current head). `_replay` (`runs.py:262-287`) compares `to` as well, so a
  reused id with another `to` is 409 `event_conflict`.
- `_REQUIRED_FOR["move"] = ("target", "to")`; `to` on any other type is 422.
- The OpenAPI diff is a new enum value and two optional fields; the generated
  clients and request goldens (`recordRunEvent.move.json`) are regenerated.

### 3.3 Fold v5: pass 3, "retime" (normative)

Pass 1 and pass 2 stay exactly as fold v4 (timers2.md §3.4), with one addition
to pass 1: a `move` is collected, not accepted as a tap.

```
pass 1 (arrival), new branch:
    if e.type == move: moves += e; continue          // judged in pass 3; no effect yet

pass 2: unchanged. Taps are checked against `seg`, ghosts and pauses at their ORIGINAL `at`.

pass 3 (retime), after pass 2 and before the terminal closes the open segment:
  B = the folded boundaries, each with its event id and current instant:
      segment starts opened by a next or lap (not the first segment),
      pause starts and pause ends whose events are user pause/resume (never a gap pause's role edges),
      plus the open pause's start (paused_since) when its pause event is a user pause
  for m in moves, in arrival order:
    t = the boundary in B whose event id == m.target
    if m.target's event is removed (in `removed`):        void(m, deleted); continue
    if t is null:                                         void(m, no_target); continue   // unknown, void, a start/stop/skip, a gap edge
    (lo, hi) = window(t)
    if !(lo < m.to < hi) or m.to > m.at:                  void(m, out_of_range); continue
    t.at = m.to; apply(m)                                 // later moves see this instant

  window(segment start S_k, k ≥ 1):   lo = S_{k-1}.start ; hi = S_{k+1}.start, else end, else +∞
  window(pause start of P_j):         lo = max(P_{j-1}.end, start.at) ; hi = P_j.end, else end, else +∞
  window(pause end of P_j):           lo = P_j.start ;                 hi = P_{j+1}.start, else end, else +∞
     where `end` = terminal.at when the run is stopped, and P ranges over ALL pauses in time order,
     gap pauses included (a user pause can't be moved into or across a gap).

then: the terminal closes the open segment (unchanged), and segments' paused_ms are their overlaps
with the (retimed) pauses, as `_segments` already computes them at the end (`run_fold.py:599-635`).
```

Properties, each pinned by a vector (§5.1):

- **Order is preserved.** A move can't cross a neighbouring boundary of its
  kind, the run's start, its end, or the move's own `at` ("now" for a live run).
  So segments keep their order, **labels and lap types never change** (unlike
  remove, timers2.md §3.2), and `seg` indices mean the same before and after.
- **A move never affects `seg` checks.** Pass 2 runs on original instants, so a
  tap made offline by a device that hadn't seen the move is checked exactly as
  it would be without it. This keeps the M1-FOLD determinism property: moves are
  arrival-ordered edits like `remove` and `reopen`, and every other tap
  commutes.
- **Segment boundaries and pause edges are independent.** A lap may be moved
  across a pause edge (taps while paused are allowed); the pause's time then
  counts towards the other segment. A pause may span a lap.
- **Strict windows.** `lo < to < hi`: no zero-length segment or pause from a
  move.
- **Moves of moves.** Every move targets the boundary's **original event**,
  never another move. Several moves of one boundary apply in arrival order; the
  last applied one wins. Each is judged against the instants left by the moves
  before it.
- **Removal wins.** A move whose target is removed (before or after it) is void
  `deleted`. Removing a moved lap merges it as usual.
- **A move that became invalid later** (a late tap from another device landed
  inside its window and is now the neighbour) is void `out_of_range` on the next
  fold. Effects are recomputed from scratch (timers2.md §3.4); the notice is
  §3.5's.
- **A move of a stale or void tap** is `no_target` (it isn't a boundary).
- **Out of scope targets:** `start` (moving the run's start changes
  `before_start` and the 7-day bound of every event), `stop` (the terminal,
  `captured_at`, and `after_stop` of later taps), `skip` (not a boundary), gap
  pauses (their edges are a stop and a reopen; Remove or Edit times handle
  them). All are `no_target`. See Q3.

### 3.4 Server write path [server]

| Run state                        | A `move`                                                                                                                                                                                          |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Open (running, paused)           | Folded like any event. The Live Activity update is sent when the open segment's start or the open pause moved (the content state's `seg_started_at`, `paused_ms_in_seg` or `alert_at` changed).   |
| Finishing                        | Merged into the run (run upsert), like `remove`.                                                                                                                                                  |
| Stopped, unedited, entry present | **Late merge**: the entry's `timing` is replaced, revision + 1, **`edited` stays false**. Exempt from `after_stop` (its `at` is later than the end by design; its `to` is bounded by the window). |
| Stopped and edited               | Void `run_edited`.                                                                                                                                                                                |
| Entry deleted                    | Void `entry_deleted`.                                                                                                                                                                             |
| Discarded                        | Void `already_closed`.                                                                                                                                                                            |

Like `remove`, a `move` has **no 7-day bound on its `at`** (timers2.md §3.4,
"remove has no 7-day bound"): it edits a stored run; its `to` is inside the run.
`_decide`'s precedence is unchanged. Per-event logging as timers2.md §4.4, with
`target` and `to`.

**MCP.** `run_action` gains `move` (`target` and `to` required; `at` is the
stamp, default now). The `INSTRUCTIONS` timing paragraph gains: "`run_action`
move with a lap, next, pause or resume event id and `to` retimes that boundary
between its neighbours; labels don't change."

### 3.5 Clients [ios] [pwa]

- **Fold ports.** `RunFold.swift` and `fold.ts` add pass 3 from the vectors.
  `RunEventType.move`, `VoidReason.outOfRange`, and `to` on the event DTOs
  (decoded as a plain optional, not `@RequiredKey`).
- **Outbox.** A `move` is a `run.event` item. It **waits for the queued item its
  `target` names**, as `remove` does (timers2.md §5.5), and for a pending reopen
  of the run. No coalescing: two quick moves of one lap both go; the last
  applied wins in the fold. (A later WP MAY coalesce unsent moves of one target
  into the latest; not required.)
- **Projection while queued.** Live: the local view folds the queued move, so
  the table and clocks show the new time at once. From an entry (stopped run
  without a local run row): as `remove`'s A14 projection (content-display.md
  §3.2): the entry stays, its timing re-projected locally with the boundary
  moved, a pending mark on the section until the ack.
- **Targets** come from the local view live (the event that opened the segment,
  the pause's and resume's ids) and from the entry's `timing` after the run
  (`segments[i].event_id`, `pauses[j].id`). **A pause's end needs the resume's
  id**, which `Timing` doesn't carry today: `TimingPause` gains an additive
  `end_id: UUID | null` (the `resume` event's id; null for a pause ended by a
  stop or a gap resume, and on pre-v5 timings). Additive; iOS decodes it as an
  optional. With `end_id` null, the pause's end has no Move.
- **Edit times holds back** while a move of the entry's run is queued, as it
  does for a remove (`holdsEditTimes`, `EntryActionsModel.swift:35-41`; PWA
  `pending`): saving times would void the move `run_edited`.
- **Notices** (timers2.md §9.3 additions): `out_of_range` → "Couldn't move that
  time: {topic}'s run changed." `deleted` and `no_target` on a move: the
  existing texts (silent / "Couldn't move that: {topic}'s run changed.").

### 3.6 Interactions

| Concern              | Behaviour                                                                                                                                                                                                                                                                                                                                        |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Ghosts and `seg`** | None: pass 2 is untouched and pass 3 can't reorder boundaries (§3.3).                                                                                                                                                                                                                                                                            |
| **Typed laps**       | Types and labels are kept (position doesn't change).                                                                                                                                                                                                                                                                                             |
| **Alerts**           | Re-planned from the moved instants, as in §2.4. A move **later** of the open segment's start can put an alert already fired back in the future: it **MUST NOT fire again**. iOS records fired `(run, seg, key)` identifiers in `RunAlerts` state (delivered notifications are not reliable after a clear); the PWA already keeps a fired record. |
| **Live Activity**    | Server push as §3.4; the app updates its own activity from the local view. No content-state change.                                                                                                                                                                                                                                              |
| **Multi-device**     | Two devices moving the same boundary: arrival order, last applied wins. A move and a remove of one lap: the remove wins (`deleted`). A move and Edit times: the edit wins (`run_edited`), as for remove.                                                                                                                                         |
| **Stats**            | Read the entry's timing; moved times flow in at the late merge.                                                                                                                                                                                                                                                                                  |

### 3.7 Compatibility: api_level 2 → 3

`move` is a new `RunEventType` and `out_of_range` a new `VoidReason`. Both are
decoded strictly by every installed build: iOS throws on an unknown event type
or void reason (`RunDTO.swift:330`, `:366`), so **one `move` in a run would
break every feed page and `getRun` on a v0.4.x iPhone**, and a v0.4.x fold would
also disagree with the server about the moved run. By client-versions.md §2 this
is a breaking change:

- `shared/api-level.json` → `api_level 3`, `min_client_level.ios = .web = 3`;
  `make api-level`, `make vectors`; in the **first Phase B server WP**.
- Effect on installed clients: a v0.4.x iPhone is refused with 426 and shows
  "Update required" (its queue is held, nothing lost, client-versions.md §4.1);
  an open PWA tab reloads to the new bundle (§5.2). The user updates from
  TestFlight once.
- `compat/supported-clients.json`: drop builds below level 3 (none can be
  checked against a level-3 server).
- **Fallback considered and rejected:** keep level 2 by having clients skip
  unknown event types and void reasons. That would need a level-3 build anyway
  to ship the tolerance, and a tolerant old fold would show the boundary at its
  old time while the server shows the new one: silently wrong data, which the
  bump exists to prevent.
- **Deploy order**: server and clients from one release tag (v0.5.0), server
  first, then the TestFlight build, as T2 did. Between the two the iPhone shows
  "Update required" for minutes.
- `CONTENT_STATE_VERSION` stays 1; APNs payloads don't change.

## 4. UX

### 4.1 The adjust-time sheet (shared by both phases)

One component per platform: iOS `QuickrUI/Components/AdjustTimeSheet.swift`, PWA
`components/runs/AdjustTimeSheet.tsx`. Inputs: `title`, `anchor` (the current
instant of the boundary, or "now" for a new tap, frozen when the sheet opens),
`range` (`lo`, `hi`), `steps`, a `preview(t) -> String` line, and
`onConfirm(t)`.

```
┌────────────────────────────────────────────┐
│ Lap at…                       Start Rest 2 │   title + what the tap opens
│                                            │
│            30 s ago · 14:02:31             │   readout: relative and clock time
│   Current lap would be 2:10 → Rest 2 0:30  │   preview line
│                                            │
│  [−5 min] [−1 min] [−30 s] [−10 s] [−5 s]  │   step chips (Phase B adds + chips)
│        [ − 1 s ]  ──────●────  [ + 1 s ]   │   fine stepper and scrubber
│                                            │
│  [ Cancel ]              [ Lap 0:30 ago ]  │
└────────────────────────────────────────────┘
```

- **Readout** shows the offset from the anchor ("30 s ago" for a new tap,
  "+0:12" / "−0:30" for a move) and the clock time with seconds.
- **Chips** step from the current value; a chip that would leave the range is
  disabled, and the value clamps to `range` (the scrubber's ends). Defaults:
  live "…at": −5 s, −10 s, −30 s, −1 min, −5 min. Move: −30 s, −10 s, −5 s, +5
  s, +10 s, +30 s, and ±1 min in a second row. (Decision D4.)
- **Fine stepper** ±1 s. **Scrubber** (iOS `Slider`, PWA `<input type="range">`)
  over the whole range, 1 s resolution, with haptic ticks each 10 s on iOS.
- **Confirm** names the result ("Lap 0:30 ago", "Move to 14:02:31"). It is
  disabled at the anchor for a move (nothing to do).
- The sheet does not tick: the range and anchor are frozen at open, so the value
  under the finger never drifts. For a live tap `hi` = the instant the sheet
  opened; confirming 20 s later still records "30 s before I opened it".
  Re-checked on confirm (§2.2).
- **Accessibility.** The scrubber is adjustable (VoiceOver increment/decrement 1
  s; the PWA's range input has `aria-valuetext` "30 seconds ago, 14:02:31").
  Chips are buttons with full labels ("5 seconds earlier"). Dynamic Type: chips
  wrap to two rows at accessibility sizes.

| Element                | iOS `accessibilityIdentifier`   | PWA `data-testid`                    |
| ---------------------- | ------------------------------- | ------------------------------------ |
| Sheet                  | `adjustTime`                    | `adjust-time`                        |
| Readout                | `adjustTime.value`              | `adjust-time-value`                  |
| Preview line           | `adjustTime.preview`            | `adjust-time-preview`                |
| Chip (signed seconds)  | `adjustTime.step.-30`, `.+10`   | `adjust-step--30`, `adjust-step-+10` |
| Fine −1 s / +1 s       | `adjustTime.minus`, `.plus`     | `adjust-minus`, `adjust-plus`        |
| Scrubber               | `adjustTime.scrubber`           | `adjust-scrubber`                    |
| Confirm / Cancel       | `adjustTime.confirm`, `.cancel` | `adjust-confirm`, `adjust-cancel`    |
| Changed-elsewhere note | `adjustTime.changed`            | `adjust-changed`                     |

### 4.2 Live (run screen and run panel)

**Phase A, "…at" entry points** (Decision D3; recommendation: both of these):

1. **Overflow menu** (discoverable). iOS `run.menu` gains, first, "Lap earlier…"
   (`run.lapAt`), or "Next earlier…" (`run.nextAt`) while a step is open, and
   "Pause earlier…" (`run.pauseAt`) while running. PWA "More" sheet: the same
   items, `run-lap-at`, `run-next-at`, `run-pause-at`. Disabled when the floor
   leaves less than 1 s ("Nothing to backdate yet").
2. **Long-press** on the primary button when it is Lap or Next, and on Pause
   (fast). iOS: a `contextMenu` on `run.primary` / `run.pause` with the one
   item, which opens the sheet. The plain tap is unchanged, so the hero button
   stays a single, safe target. PWA: a 500 ms pointer press on `run-primary` /
   `run-pause` opens the sheet directly (`contextmenu` is suppressed on that
   button); a short tap is unchanged.

active-surfaces.md §2.2's "no duplication" rule is respected: "Lap earlier…" is
a different action from Lap.

**Phase B, moving a live boundary** (Decision D5; recommendation: tappable
rows): every closed row of the live table (`run.step.lap.<n>`, step rows that
are done, and pause rows) becomes tappable, with a chevron, and opens a
**boundary sheet**: "Rest 2 started at 14:02:31" with **Move…** (the adjust-time
sheet over that boundary's window) and **Remove…** (the existing confirm, now
also live). The open segment's row moves its **start** ("Started late? Move the
start of Rest 2"). This amends active-surfaces.md §2.1 "The table contains **no
buttons**": rows are navigation, not controls, and none duplicates a control.
Ids: row `run.step.lap.<n>` keeps its id and gains the `.isButton` trait; sheet
`run.boundary`, actions `run.boundary.move`, `run.boundary.remove`. PWA:
`data-testid="run-row-<i>"`, `run-boundary-move`, `run-boundary-remove`.

### 4.3 After the run (entry detail)

- **Phase B, per-row Move.** Each segment row except the first, and each pause
  row, gains **Move…** next to Remove: iOS as a second trailing swipe action and
  in the row's context menu; PWA as an `IconButton` "Move" (`clock` icon). It
  opens the adjust-time sheet over the boundary's window (computed from the
  entry's timing). A pause row opens a two-choice sheet first ("Move start" /
  "Move end"; "Move end" absent when `end_id` is null). Ids:
  `entry.timing.move.<i>`, `entry.timing.pause.move.<j>` / PWA
  `entry-timing-move-<i>`, `entry-timing-pause-move-<j>`. Disabled with the same
  rules as Remove (pre-v2 null ids, pending, edited).
- **Draggable boundaries: not now.** A timeline with drag handles is costly to
  build twice, hard to make accessible and imprecise on a phone at second
  resolution. The steppers cover it. (Q2.)
- **Edit times stays**, relabelled **"Edit all times…"**, for what Move can't
  do: add a pause, change a segment's step, move the start or the end. iOS gains
  the PWA's warning in the sheet ("Resume and late taps stop working once you
  save."), and both show it before the first save. It moves **up**, beside
  Resume run, so it is reachable without scrolling past the rows.
- **Phase A only** (if Phase B is not approved): the entry detail is unchanged
  except the relabel, the warning and the position; moving a past boundary stays
  Edit times' job.

## 5. Tests

### 5.1 Shared vectors

**Phase A** (no generator version change: cases only; the fold is v4):

- `run-fold-vectors.json` new cases: `lap-backdated-applies` (a lap 30 s before
  now after a pause, `seg` = open index, the open lap starts at `t`),
  `lap-backdated-typed` (tiktok: the backdated lap is "Rest 2"),
  `lap-backdated-crosses-pause` (the pause's time splits between the two
  segments), `lap-backdated-below-floor-skip-stale` (why `skip` is in the floor:
  the skip goes `stale`), `lap-backdated-in-ghost-window-stale` (why lap removes
  are), `lap-backdated-and-offline-lap-two-devices` (the earlier by `at`
  applies), `pause-backdated-spans-lap`, `next-backdated`.
- New `run-backdate-floor-vectors.json` (generator
  `backend/tests/test_run_backdate_floor_vectors.py`, reference
  `backend/app/services/run_backdate.py`, a pure function the MCP description
  quotes): inputs `kind` and a local view's events (server and queued, any
  effects), output `floor` or null (nothing to backdate). Cases: plain, with
  skip, with pause/resume (lap ignores them, pause doesn't), with a remove of a
  lap, of a pause, of an unknown target, with a reopen, queued events only.

**Phase B** (`GENERATOR_VERSION 4 → 5`, fold v5):

- `move-lap-earlier`, `move-lap-later`, `move-lap-out-of-range-before-previous`,
  `move-lap-out-of-range-after-next`, `move-lap-beyond-own-at` (live "now"),
  `move-lap-equal-to-neighbour-out-of-range` (strict),
  `move-open-segment-start`, `move-next-step-boundary`, `move-pause-start`,
  `move-pause-end`, `move-open-pause-start`, `move-pause-into-gap-out-of-range`,
  `move-lap-across-pause`, `move-twice-last-wins`,
  `move-second-judged-after-first`, `move-then-remove-deleted`,
  `remove-then-move-deleted`, `move-stale-lap-no-target`,
  `move-start-no-target`, `move-stop-no-target`, `move-gap-edge-no-target`,
  `move-typed-laps-keep-labels`, `move-then-late-tap-in-window-out-of-range`,
  `move-offline-tap-seg-unaffected`, `move-on-stopped-run-late-merge`,
  `frozen-move-run-edited`, `timing-pause-end-id`.
- `live-activity-vectors.json`: `update_moved_open_segment` (an update after a
  move of the open lap's start; `seg_started_at` and `alert_at` follow).

### 5.2 Host tests

| Suite                                                                                                                                                        | Phase | What                                                                                                                                                                                                                                    |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `backend/tests/test_run_fold_vectors.py`, property test                                                                                                      | A, B  | The new cases; B: the M1-FOLD property with moves arrival-ordered like removes.                                                                                                                                                         |
| `backend/tests/test_runs_api.py`                                                                                                                             | B     | `move` live, finishing, late merge (revision + 1, `edited` false), edited → `run_edited`, deleted entry, discarded, 422 without `to` or `target`, 409 replay with another `to`, LA push sent only when the open segment or pause moved. |
| `backend/tests/test_mcp_*.py`                                                                                                                                | A, B  | A: backdated `run_action lap` applies; B: `run_action move`.                                                                                                                                                                            |
| `backend/tests/test_client_versions.py`                                                                                                                      | B     | Reads the levels from the file (no edit; the bump is data).                                                                                                                                                                             |
| QuickrCore `RunFoldVectorTests`, `RunClockTests`                                                                                                             | A, B  | The vectors; `backdateFloor` vectors; `stamp` unchanged for ordinary taps.                                                                                                                                                              |
| QuickrData `RunWritesTests`, outbox tests                                                                                                                    | A, B  | A: `tap(.lap, at:)` skips the clamp and enqueues; a value ≤ floor is refused. B: a move waits for its target and for a pending reopen; projection from an entry; `holdsEditTimes`.                                                      |
| QuickrData `RunAlertsTests`                                                                                                                                  | A, B  | Backdated lap: past alerts not scheduled; B: a later move doesn't re-fire a fired alert.                                                                                                                                                |
| QuickrUI `AdjustTimeModelTests`                                                                                                                              | A     | Clamping, chip enablement at the edges, readout text, frozen anchor.                                                                                                                                                                    |
| PWA `runFold.vectors.test.ts`, `clock.test.ts`, `kinds.test.ts`, `alerts.test.ts`, `AdjustTimeSheet.test.tsx`, `RunPanel.test.tsx`, `TimingSection.test.tsx` | A, B  | The same, on the PWA; `RunPanel`: "Lap earlier…" sends `lap` with the chosen `at` and `seg`; long-press opens the sheet; B: a row tap opens the boundary sheet; entry Move sends `move`.                                                |

### 5.3 UI tests (simulator, iOS) and PWA component tests

Per the repo's rules: type once and assert (no retries), one result bundle per
run, build-for-testing before the simulator slot.

- **A:** `RunUITests+LapAt`: start a stopwatch run on the fake server
  (`UITestRuns`), open `run.menu` → `run.lapAt`, tap `adjustTime.step.-30`,
  assert `adjustTime.value` reads "30 s ago", confirm; assert `run.step.lap.1`
  exists and `run.segment` reads at least "0:30". Then the long-press path on
  `run.primary` opens `adjustTime`.
- **B:** `RunUITests+Move`: lap twice, tap `run.step.lap.1`,
  `run.boundary.move`, `adjustTime.step.-10`, confirm; assert the row's duration
  grew by 10 s and the next shrank. `EntriesTests`: open a stopped timed entry,
  `entry.timing.move.1`, `adjustTime.step.+5`, confirm; assert the durations and
  that `entry.resume` is still shown (not edited).
- **PWA:** the same three flows as vitest + Testing Library tests (the repo has
  no Playwright suite).

### 5.4 Device checks (not automatable)

Lock-screen Live Activity after "Lap earlier…" and after a move of the open lap
(the segment timer jumps); an alert pending for the moved lap fires at the new
instant, and one already fired doesn't fire again.

## 6. Work packages

Estimates: **S** ≈ half a day, **M** ≈ 1–2 days for one agent. Pools: **be**
(backend), **host** (QuickrKit host tests), **sim** (simulator), **fe** (PWA).

```
Phase A (api_level 2, ships in a v0.4.x patch)

  A1 FLOOR ──┬──► A2 IOS-AT ──┐
             └──► A3 PWA-AT ──┼──► A5 RELEASE-A
  A4 DOCS-A ──────────────────┘

Phase B (api_level 3, v0.5.0)

  B1 FOLD-V5 ──► B2 SERVER-MOVE ──┬──► B3 IOS-PORT ──► B5 IOS-MOVE-UI ──┐
                                  └──► B4 PWA-PORT ──► B6 PWA-MOVE-UI ──┼──► B7 RELEASE-B
  A2 ─────────────────────────────────────────────────► B5             │
  A3 ─────────────────────────────────────────────────► B6             │
  B8 DOCS-B ───────────────────────────────────────────────────────────┘
```

| WP             | Pool           | Est | Depends on  | Scope                                                                                                                                                                                                      |
| -------------- | -------------- | --- | ----------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A1 FLOOR       | be + host + fe | S   | —           | `run_backdate.py` reference, `run-backdate-floor-vectors.json` and generator, the Phase A fold cases (no generator bump), `RunClock.backdateFloor`, `clock.ts` `backdateFloor`, vector tests on all three. |
| A2 IOS-AT      | host + sim     | M   | A1          | `AdjustTimeSheet` + model, `RunWrites.tap(at:)`, menu items and long-press on `run.primary`/`run.pause`, changed-elsewhere re-check, alert re-plan check, `RunUITests+LapAt`.                              |
| A3 PWA-AT      | fe             | M   | A1          | `AdjustTimeSheet.tsx`, `useRunActions.tap({at})`, "More" items and long-press, tests.                                                                                                                      |
| A4 DOCS-A      | —              | S   | —           | Amend timers.md §5.1(4), active-surfaces.md §2.2/§6.1 (menu items), the MCP `run_action` description; Edit times relabel, warning and position (copy-only on both clients, may ride in A2/A3).             |
| A5 RELEASE-A   | —              | S   | A2, A3, A4  | v0.4.2 tag, TestFlight; no level change, no server deploy needed.                                                                                                                                          |
| B1 FOLD-V5     | be             | M   | (A1 merged) | `run_fold.py` pass 3, `out_of_range`, `Event.to`, `TimingPause.end_id`, vectors v5 and the LA case, property test.                                                                                         |
| B2 SERVER-MOVE | be             | M   | B1          | **The api_level bump (2 → 3)**, migration `to_at`, `RunEventIn/Out.to`, `_REQUIRED_FOR`, `_replay`, late-merge rules, LA push condition, MCP `move`, OpenAPI + goldens, compat list, tests.                |
| B3 IOS-PORT    | host           | M   | B1, B2      | `RunFold.swift` pass 3, DTOs (`to`, `end_id`, new enum cases), outbox target wait, projection from an entry, `holdsEditTimes`, notices, fired-alert record.                                                |
| B4 PWA-PORT    | fe             | M   | B1, B2      | `fold.ts` pass 3, generated client, `kinds.ts` `waitsFor`, projection, notices.                                                                                                                            |
| B5 IOS-MOVE-UI | sim            | M   | B3, A2      | Tappable live rows and the boundary sheet (Move, live Remove), entry-detail Move, `RunUITests+Move`, `EntriesTests` move flow.                                                                             |
| B6 PWA-MOVE-UI | fe             | M   | B4, A3      | The same on the PWA.                                                                                                                                                                                       |
| B7 RELEASE-B   | —              | S   | B5, B6, B8  | v0.5.0-rc1 → v0.5.0; server first, then TestFlight; device checks (§5.4).                                                                                                                                  |
| B8 DOCS-B      | —              | S   | B2          | timers2.md banner pointing here for fold v5; content-display.md §3.2 (Move beside Remove), active-surfaces.md §2.1 (rows tappable), client-versions.md level history.                                      |

Critical paths: Phase A is A1 → A2 → A5, about 2–3 days. Phase B is B1 → B2 → B3
→ B5 → B7, about 6–8 days. The fe chain (B4 → B6) runs beside it.

## 7. Decisions needed from the user

| #   | Question                                             | Options (recommended first)                                                                                                                                |
| --- | ---------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| D1  | Scope                                                | **(c) Phase A now, then Phase B**; (b) Phase A only, plus the Edit times tidy-up; (a) Phase B only.                                                        |
| D2  | Is an api_level bump to 3 acceptable for Phase B?    | **Yes** (one forced TestFlight update and PWA reload, at v0.5.0); no (then Phase B is off and past boundaries stay Edit times' job).                       |
| D3  | Live gesture for "Lap earlier…"                      | **Menu item + long-press on Lap/Next/Pause**; menu item only; a visible "−30 s" button beside Lap (fastest, but a second target next to the hero button).  |
| D4  | Step sizes                                           | **Live: −5 s, −10 s, −30 s, −1 min, −5 min, ±1 s, scrubber. Move: ±5 s, ±10 s, ±30 s, ±1 min, ±1 s, scrubber**; a smaller set (−10 s, −30 s, −1 min only). |
| D5  | Live rows tappable (to Move and Remove during a run) | **Yes**, amending "the table has no buttons"; no: Move only from the entry after the stop, and live only "…earlier" for new boundaries.                    |

## 8. Open questions

- **Q1** Should "Lap earlier…" remember the last offset used (pre-select −30 s
  next time)? Default: no; the chips are one tap.
- **Q2** Draggable timeline on the entry detail: defer until the stepper sheet
  has been used.
- **Q3** "Stop earlier…" and moving a run's start or stop. Both are wanted
  eventually ("I forgot to stop"); a backdated stop is free on the wire but
  voids this device's own later taps with notices, and moving `start` changes
  `before_start` for every event. A follow-up spec.
- **Q4** Coalescing unsent moves of one target in the outbox (§3.5). Default:
  no.

## Traceability

| Requirement (user's words)                               | Where                 |
| -------------------------------------------------------- | --------------------- |
| "move the lap points any amount forward or back"         | §3 (move), §4.2, §4.3 |
| "during a live session … forgot to press lap … 30 s ago" | §2 (Lap at…), §4.2    |
| "or post hoc"                                            | §3.4 late merge, §4.3 |
