# Spec: moving lap and pause boundaries (live and after the run)

**Status:** approved for implementation (revision 2, 2026-11-29; decisions D1–D5 taken, §7; Codex r1 folded in, §9). **Applies to:** the backend, the PWA, the iOS app and the MCP server. **Builds on:** [timers.md](timers.md) (v1: §3.8 Edit times, §4 the fold, §5.1 stamping), [timers2.md](timers2.md) (fold v4: §3.4 replay, §3.5 the `seg` guard and ghosts, §3.6 late merges, §5.5 the outbox, §8 Live Activity, §9 alerts), [active-surfaces.md](active-surfaces.md) (run screen and panel), [content-display.md](content-display.md) §3.2 (entry detail, Remove) and [client-versions.md](client-versions.md) (API levels). Where this spec is silent, those hold.

**Normative language.** **MUST**, **MUST NOT**, **SHOULD** and **MAY** follow RFC 2119. **[server]**, **[ios]**, **[pwa]** and **[mcp]** mark where a rule applies.

## Purpose

The user's words (2026-11-28):

> "It would be great to be able to actually move the lap points any amount forward or back, both during a live session (e.g. I forgot to press lap but I know it was about 30 s ago) or post hoc."

There are two jobs here:

1. **Live, a boundary that was never tapped.** "I forgot to press Lap 30 s ago." This is a new boundary at an earlier instant.
2. **Live or after the run, a boundary that exists but is in the wrong place.** "I pressed Lap late" or "Run 2 really started at 14:02". This moves an existing boundary.

The spec solves job 1 with **"Lap at…"**, a lap tap with a chosen earlier `at`. It needs **no wire change and no API level bump** (Phase A, §2). It solves job 2 with a new event, **`move(target, to)`**. That needs `api_level 3` (Phase B, §3). The user chose **both, in that order** (D1).

## Glossary

| Term | Meaning |
| --- | --- |
| **Boundary** | An instant that splits a run's time: a segment boundary (the `next` or `lap` event that opened a segment) or a pause edge (the instant a folded pause starts or ends). |
| **Backdated tap** | A `lap`, `next` or `pause` whose `at` is an instant the user chose, earlier than now, instead of the stamp of the tap (§2). |
| **Local view** | `L`: the run's events this device knows (the server's plus its own queued ones), folded together (timers2.md §5.5). |
| **Floor** | A conservative lower bound for a backdated tap's `at`: the latest instant in `L` that a tap at an earlier instant could change the meaning of (§2.2). |
| **No-change check** | The normative guard on a backdated tap: folding `L` with the tap leaves every event of `L` with its effect and every segment and pause with its owner (§2.2). |
| **Move** | The event `move(target, to)`: it retimes the boundary that `target` names to the instant `to` (§3). |
| **Gap** | The stopped interval `[S.at, R.at]` of a reopened stop `S` and its reopen `R` whose gap pause isn't removed (timers2.md §3.4). Its edges are never movable and bound every window. |
| **Window** | The open interval a move's `to` must lie in: strictly between the boundary's neighbours and the nearest gap edges in the folded run, and never after the move's own `at` (§3.3). |
| **Adjust-time sheet** | The one UI component both phases share: a time readout, step chips, a fine stepper and a scrubber over the allowed range, with a confirm button (§4.1). |

## 1. Today (origin/main at `ec86b5fd`, v0.4.1)

### 1.1 Edit times: where it is, and what it can't do

| Question | iOS | PWA |
| --- | --- | --- |
| Where is it? | The entry's edit screen (history → entry), in the timing card, as a small secondary button under the rows and skipped steps: `EntryTimingSection.swift:110`, id `entry.timing.edit`. The sheet is `TimingEditorSheet.swift`. | The entry edit page (`EntryEditPage.tsx:131`, `TimingSection.tsx:345-352`), a button "Edit times" under the rows; the sheet is `TimingEditor.tsx`. |
| Discoverable? | Weakly. It sits at the bottom of the timing card, below every row and the skipped list, so a long run pushes it off screen. Nothing on the run screen, the tile or the "Saved" toast leads there. The rows themselves aren't tappable for time. | The same: a plain button under the rows. The sheet's description warns that later taps are ignored after saving; iOS has no such warning. |
| Open (live) run? | **No.** An open run has no entry, so there is no edit screen. The spec says so: "Only stopped runs can be edited. An open run's times are corrected by stopping it and editing the entry" (timers.md §3.8). | **No**, for the same reason. |
| Offline? | **No.** "Edit times once this run has synced." when the entry is local-only or there's no writer (`EditModel.swift:304-313`). `PATCH` is online-only (`TopicWrites.swift:230-241`). | **No.** `useUpdateEntry` is online, like every PWA entry edit. |
| Cost of using it | The save sets `timing.edited` and `runs.edited` (timers.md §3.8). From then on **Resume run and Remove disappear** for that entry, and every later tap from another device is void `run_edited` (timers2.md §3.6). It is the "big hammer". | The same. |
| Granularity | Every boundary is a time field with seconds. Moving one lap by 30 s means finding its row, opening the field and typing a clock time. | The same. |

### 1.2 Remove

`remove(target)` voids a lap boundary (the lap joins the previous segment) or a pause (timers2.md §3.4). It works offline and keeps `edited` false, so Resume still works. **It is offered only on the entry detail, after the run has stopped** (content-display.md §3.2). The live table has no row actions (active-surfaces.md §2.1: "The table contains **no buttons**"), and `remove` is not a `RunAction` kind (active-surfaces.md, review K-S3). So, live:

- **A forgotten lap can't be added afterwards.** The only way is to stop, open the entry, Edit times, add a segment by hand, and lose Resume.
- **A lap can't be moved, or even removed, while the run is open.** "Remove and re-tap" isn't possible live either: Remove is not on the run screen, and a re-tap lands at _now_.

### 1.3 What the code already allows (and why Phase A is cheap)

- **The server takes any `at`** within `2000-01-01 ≤ at ≤ server_now + 24 h` (`RunEventIn.at`, `check_captured_at`; timers.md §5). Nothing compares a tap's `at` with the run's latest event, and nothing may: a device's offline queue legitimately delivers taps earlier than events other devices sent since. The fold sorts taps by `at` (timers2.md §3.4, pass 2), so **a lap with an earlier `at` already lands in the right place**, provided its `seg` matches the segment open at that instant.
- **The MCP `run_action` already takes `at`** (`mcp_server.py:429-433`) and sends the current `open.index` as `seg` whatever the `at`. An agent can already backdate a lap, unchecked; only the two apps can't.
- **The clients forbid it on purpose.** Every run event is stamped `max(device_now + offset, latest + 1 ms)` (timers.md §5.1(4); `RunClock.stamp`, `clock.ts` `stampRunEvent`). That is the one rule Phase A relaxes, for explicit backdated taps only.

## 2. Phase A: "Lap at…" (backdated taps, no wire change)

### 2.1 Semantics

A backdated tap is an ordinary `lap`, `next` or `pause` event whose `at` is the chosen instant. The server's write path, the fold, the vectors' generator and every v0.4.x client handle it **unchanged**: they already order taps by `at`. Nothing new travels on the wire, so **no API level bump** (client-versions.md §2: "Additive changes bump nothing", and this isn't even additive). The REST endpoint MUST NOT refuse an earlier `at` (§1.3); the guard lives in the two apps and in MCP (§2.2, §2.4).

| Tap | Offered when | Effect |
| --- | --- | --- |
| **Lap at…** | Lap is offered now (primary or secondary) | A `lap` at `t`: the open segment closes at `t` and the new lap's clock starts at `t` (it already shows "0:30" when the sheet closes). |
| **Next at…** | Next is offered now (a step is open) | A `next` at `t`, as above, opening the next step. |
| **Pause at…** | The run is running (not paused) | A `pause` at `t`: the run is paused from `t` and is paused now. Its later `resume` names it as usual. Time in `(t, now]` moves from active to paused. |

"Stop at…" is **out of scope** (open question Q3): a backdated stop is also free on the wire, but it voids this device's own taps after `t` (`after_stop`, with notices) and moves the entry's `captured_at`, which needs its own review.

### 2.2 The floor and the no-change check [ios] [pwa] [mcp]

The promise to the user is: **a backdated tap never changes the effect of an event this device already knows about, and never changes which event owns a segment or a pause.** It only adds one boundary. The time it claims comes out of the segment (Lap/Next) or the active time (Pause) it lands in, and a backdated pause MAY span earlier laps: their segments gain paused time (timers.md §4.2: "taps while paused are allowed"). The promise is enforced in two layers.

**The no-change check (normative).** Let `F = fold(L)` and `F' = fold(L + c)`, where `c` is the candidate tap (`seg = F.open.index` for lap and next). `c` is allowed iff all of these hold:

1. `c` is offered by §2.1 in `F` (the run is open; a pause needs `running`);
2. `floor(kind, L) < c.at ≤ now`, `now` being the stamp a plain tap would get (§2.3);
3. `F'.effects[c] = applied`;
4. for every event `e` of `L`: `F'.effects[e] = F.effects[e]` (the effect **and** the void reason);
5. the segment owners are unchanged, compared on `(event_id, opened_by, started_at, ended_at)` of each closed segment (not `paused_ms`, which a backdated pause changes on purpose):
   - lap, next: `F'`'s first `len(F.segments)` closed segments equal `F.segments`; `F'` has exactly one more closed segment, which starts at `F.open.started_at` and ends at `c.at`; `F'.open.index = F.open.index + 1` and `F'.open.started_at = c.at`. With `c` applied (3), this says `c` is the new last opener and the old open segment kept its opener;
   - pause: `F'.segments` equal `F.segments`, and `F'.open` has `F.open`'s index and `started_at`;
6. the pause owners are unchanged: `F'.pauses` (closed, each with its `id`, `start` and `end`) equal `F.pauses`, and `F'.paused_since` is `c.at` (pause) or `F.paused_since` (lap, next).

Why 5–6 pin the open owners too, without an opener id on `open` or an owner id on the open pause: an applied `next`/`lap` opens a segment at its own `at`, and every applied `next`/`lap` of `L` is at or before the floor, so the segment of `F'` that opens at `c.at > floor` is opened by `c`. For a pause, `c` is the only applied pause after the floor, so the pause open at `c.at` is `c`'s. For a lap or next, `paused_since` is unchanged, every pause and resume keeps its effect (4) and no reopen is after the floor, so no gap takeover or other pause can have replaced the open pause's owner. Vectors `backdate-open-segment-owner` and `backdate-open-pause-owner` pin both. Every quantity in 3–6 is part of the fold's existing output (`RunState`: `effects`, `segments` with `event_id` and `opened_by`, `open`, `pauses` with `id`, `paused_since`), so the check needs no new fold output on any platform.

Conditions 4–6 are the promise, mechanically. They catch every case the review raised: a pause before an applied `resume` (that resume no longer names the open pause and goes `stale`: condition 4); a lap before a `stale` lap whose `seg` would then match (4); a lap before or inside a removed lap's ghost window (the ghost stops counting, so later taps go `stale`: 4 and 5); a pause before a void `already_paused` pause or a void `resume` (their reasons change: 4).

**The floor (the UI's range).** The sheet needs a range before the user picks a time, so each platform also computes a conservative lower bound from `F`:

```
floor(lap | next) = max( start.at,
                         at of every APPLIED next, lap, skip, reopen,
                         at of every APPLIED remove whose target is a lap,     // the ghost window's end
                         at of every VOID next, lap, skip with reason stale or no_step )
floor(pause)      = max( start.at,
                         at of every APPLIED pause, resume, reopen,
                         at of every VOID pause or resume with reason already_paused, not_paused or stale,
                         alert_floor )                                          // §2.4, "Alerts [ios]"
allowed range     = [floor + 1 ms, min(now, start.at + 7 days)]     (empty when lo > hi)
```

Why each term is there, and why the rest are not:

- **Applied `next`, `lap`, `skip`.** A lap before one of these changes the `seg` that event was checked against and voids it `stale` (a lap before a `skip` makes the skip stale). After the latest of them, the open segment at `t` is the open segment now, so `seg = open.index` is right.
- **Void `next`, `lap`, `skip` (`stale`, `no_step`).** A new boundary before one of them can make its `seg` match, so it would start to apply.
- **Applied `remove` of a lap.** A removed lap is a **ghost** for taps between it and its removal (timers2.md §3.5). A tap inside that window counts the ghost, and a tap before the removed lap can stop it from being a ghost. After the remove's `at`, no ghost covers `t`.
- **Applied `reopen`.** Before a reopen the run was stopped, or inside a gap whose pause the gap owns; a tap there lands in stopped time.
- **`pause`, `resume`, and their void forms.** A pause before an applied resume ends up `already_paused` or turns that resume `stale`; before a void one it changes that resume's or pause's reason. A **lap** may cross pauses freely, so pauses are not in the lap floor, and laps are not in the pause floor.
- **Not in the floor:** void events whose reason doesn't depend on the open segment or pause at their instant (`deleted`, `before_start`, `after_stop`, `too_long`, `merged`, the frozen reasons); removes of pauses and of reopened stops (a removed pause is skipped before any state check, and a removed gap is active time); stops (while the run is open, every stop in `L` is a reopened one, earlier than its reopen). An event in the future (`at > now`, another device's skewed clock) that is in the floor makes the range empty. That is right: it already "happened" after now.
- **The seven-day cap.** The fold voids a tap after `start.at + MAX_RUN_MS` (`too_long`, inclusive bound), and an open run can outlive it. So the range's top is `min(now, start.at + 7 days)`; a run whose ordinary stamp is past the cap has an empty range when the floor is past it too (vector `backdate-past-seven-days`).
- **Deliberately conservative.** The floor counts void `stale`, `no_step`, `already_paused` and `not_paused` events whether or not a given candidate would actually change their reason, and a future-dated one empties the range. Some excluded times are therefore safe by the check. That is accepted: such events are rare (a double tap, a skewed clock), the floor stays a closed formula every port can compute without searching, and the failure mode is "you can't backdate that far", never a changed event. Vectors `backdate-future-stale-lap-empty` and `backdate-void-resume-in-floor` pin it.

**The floor is sufficient.** For `t` in the range, conditions 3–6 hold. A property test proves it over the floor vectors and over random runs (§5.1, §5.2): for each case with a non-empty range, `t` at its bottom, its midpoint and its top all pass the check. The check still runs on every confirm: the check is the guarantee, and the floor is the UI.

**Where it runs.** One pure module per platform: the backend reference `app/services/run_backdate.py` (`backdate_floor`, `check_backdate`), QuickrCore `RunBackdate` (`floor(kind:…)`, `check(…)`) and the PWA's `lib/runs/backdate.ts` (`backdateFloor`, `checkBackdate`), pinned by a new vector file (§5.1). The sheet's range is computed when it opens, and the check is **re-run on confirm** against the local view at that moment (another device's tap may have arrived):

- if the run is no longer open, the sheet closes (the run screen already shows why);
- if `c` fails the check, the sheet shows "Something changed on this run. Pick the time again." (`adjustTime.changed`) and stays open, with the range recomputed and the value clamped into it;
- if the recomputed range is empty, the note reads "Nothing to backdate now." and only Cancel is enabled.

**What the guarantee can't cover.** It is about `L`. An event this device hasn't seen (another device's offline tap, a remote skip) is not protected; see "Multi-device" in §2.4.

### 2.3 Stamping [ios] [pwa]

timers.md §5.1(4) is amended:

> 4. **Monotonic per device**, except backdated taps. … A **backdated tap** (lap-move.md §2) is stamped at the chosen instant `t`, which MUST pass the no-change check (lap-move.md §2.2). Its `seg` is the open segment's index in the local view. It takes part in `latest` like any event; because `t ≤ now`, it never pushes the next ordinary stamp past `now`.

Here `now` is `stamp(device_now, offset, L)`: the stamp an ordinary tap would get at the moment the sheet opened. `RunWrites.tap` (iOS) and `useRunActions.tap` (PWA) gain an optional `at` parameter. When it is set, the writer skips `stamp`/`stampRunEvent`, runs the no-change check against the local view, and throws (iOS) or rejects (PWA) when it fails. Otherwise it enqueues as usual. Everything else (outbox ordering, the 450 ms cooldown, the optimistic local view) is unchanged.

### 2.4 Interactions

| Concern | Behaviour |
| --- | --- |
| **`seg` and ghosts** | Covered by the floor (§2.2): above it, `expected_seg(t) = open.index`. The tap's `seg` is `open.index`. |
| **Typed laps (run/rest)** | Unchanged: the backdated lap is the next lap in order, so it takes the type `next_lap_type` shows (timers2.md §3.2). The sheet's subtitle says which: "Start Rest 2". |
| **Alerts: the policy** | **On the device that made it, a backdated tap MUST NOT fire, late, an alert whose instant is at or before the moment the tap is confirmed, on either platform**, and an alert that has fired there MUST NOT fire again. Other devices are the exceptions in "Alerts on other devices" below. The new segment's alerts are measured from `t`; the ones still in the future are planned as usual. |
| **Alerts [ios]** | Already true for Lap/Next: the planner schedules only instants after now (`RunAlertPlan.requests`), and the scheduler's re-plan removes the closed segment's pending alerts. For **Pause at…**, iOS keeps no fired record, so an alert that fired in `(t, now]` would be planned again after the resume (its instant moves later by the paused time). Hence `alert_floor` (§2.2): the latest instant `≤ now` of the open segment's alerts, computed as the planner computes them (`seg_started_at + paused overlap + at_ms`), or nothing when there is none. Pause at… can't go back past an alert that has fired. Phase B's fired record (§3.6) lifts this. |
| **Alerts [pwa]** | `alertSchedule` fires alerts up to `LATE_DROP_MS` (30 s) late. So a backdated Lap/Next **records as fired**, in the same `localStorage` record (`RunAlerts.tsx`), the keys (`alertKeys`) of the new segment's alerts whose instant is at or before the confirm instant, before the optimistic state renders. The fired record is keyed by `seg_started_at`, so the closed segment's fired alerts don't carry over, and nothing re-fires. `alert_floor` applies to Pause at… exactly as on iOS, so the platforms agree. |
| **Alerts on other devices** | The policy above is guaranteed **on the device that made the backdated tap**. Elsewhere: another iOS device re-plans from the pulled state and schedules only future instants (no late fire); another PWA tab or device can fire, once, an alert of the new segment that is at most 30 s late when the event reaches it (its catch-up window; the fired record is keyed by `seg_started_at`, so it never fires twice). A backdated pause made elsewhere (or through MCP) can push an alert that already fired on this iOS device into the future, so it can fire once more after the resume. Accepted for Phase A (two devices on one run and a forgotten pause past an alert); Phase B's move-proof fired record (§3.6) removes the re-fire on iOS, and the PWA's catch-up stays bounded at 30 s. v0.4.x clients behave like "another device". |
| **Live Activity** | The mechanism is unchanged. The app updates its own activity from the local view after the tap. The server sends an `update` for **every applied event** (`after_run_event`) and computes the whole content state from the stored state, so `seg_started_at = t`, and `paused_ms_in_seg` and `alert_at` follow. No content-state change, so `CONTENT_STATE_VERSION` stays 1. The lock-screen segment timer jumps to 0:30 at once. |
| **Multi-device** | A backdated tap can change the effect of an event this device hadn't seen. Device A laps at `t` (backdated) with `seg = k`; device B tapped Lap at `t2 ∈ (t, now)` with `seg = k`, and A hadn't received it. Whichever arrives first, the fold sorts by `at`: A's lap applies and B's is `stale`, even if B's was applied and acked before A's arrived. The same holds for B's `skip` or `next` with `seg = k`. B's `pause` and `resume` are unaffected by a lap. A's backdated pause before B's unseen resume makes that resume `stale`, and the run stays paused. This is the class timers.md §4.2 accepts for double taps ("stale makes double taps safe"), extended in time. |
| **…its effects on the devices** | No notice: notices come only from the ack of a device's own event (timers2.md §9.3), and `stale` is silent. B's lap disappears from B's view at its next pull (the run's feed upsert). Its optimistic local view is replaced by the server state, and its Live Activity updates from the server's push for A's event. A's own view already shows what its local fold predicted, except for B's event, which it learns from the same pull. |
| **Offline outbox** | Unchanged. The backdated tap is a normal `run.event` item; it waits for the run's start and for a pending reopen (timers2.md §5.5). A later ordinary tap on the same device is queued behind it (FIFO) with `seg = k + 1`, and it applies in either arrival order at the server, because pass 2 is by time. |
| **v0.4.x clients** | They decode and fold it like any tap. A device on v0.4.1 watching the same run sees the lap at `t`. |
| **Widgets, Controls, Siri, LA buttons** | Not offered: these are one-tap surfaces. "Lap at…" lives in the app only. |
| **MCP [mcp]** | When `run_action` gets an explicit `at` for `lap`, `next` or `pause` that is earlier than the server's now, it runs `check_backdate` over the server's stored events (MCP has no queue, so `L` is the stored run, and `now` is the server clock at the call). Condition 1 is relaxed to "the run is open" (MCP may lap during a step, which the apps' primary button doesn't offer); on a run that isn't open, a lap or next is refused as without `at`, and a pause keeps its old handling as a late tap (timers2.md §3.6). The check, that decision and the write happen in one writer transaction, so a tap or stop landing after MCP's first read can't slip past it. `alert_floor` is not applied: alerts are device-local and the server has no fired record (see "Alerts on other devices"). When the check fails, the tool stores **nothing** and returns an error that names the reason: "`at` must be after {the floor, as a clock time}" or "`at` would change an existing event ({event id})". The description gains: "`at` may be earlier than now for lap, next and pause, after the run's last boundary of that kind; the tool refuses a time that would change an existing tap." Other kinds with an explicit `at` are unchanged (Q3). This is server code, so Phase A deploys the backend (§6). |

## 3. Phase B: `move(target, to)` (api_level 3)

### 3.1 Why a new event (and not remove + re-tap, or Edit times)

- **Remove + a backdated lap** can only move the **last** boundary: a remove makes the boundary a ghost, and a new lap inside the ghost window shifts the expected `seg` of every later tap, so later laps go `stale`. It is also two events that can half-apply (the remove lands, the lap is stale). Rejected.
- **Edit times** works only after the stop, only online, and marks the run edited (no Resume, no late merges). It stays for structural edits (§4.3).
- A **move** keeps the boundary's identity (its id, its position in the order, its lap type and label), works live and offline, and on a stopped run is a late merge that keeps `edited` false, like `remove`.

### 3.2 Wire [server]

```
RunEventType   += "move"
RunEventIn.to:  AwareDatetime | null   // move only (required): the boundary's new instant.
                                       // check_captured_at bounds; truncated to ms like `at`.
RunEventIn.target                       // move (required): a next, lap, pause or resume event of this run
RunEventOut.to: datetime | null         // echoed; null for every other type
VoidReason     += "out_of_range"        // a move whose `to` is outside its window (§3.3)
TimingPause    += start_id: UUID | null, end_id: UUID | null   // the two edges' provenance (§3.3)
```

- `at` is the move's own stamp (the tap that made it), stamped like any event (monotonic per device, timers.md §5.1). `to` is the boundary's new time.
- Storage: `run_events.to_at timestamptz NULL` (an Alembic migration on the current head). `_replay` (`runs.py:262-287`) compares `to` as well, so a reused id with another `to` is 409 `event_conflict`.
- `_REQUIRED_FOR["move"] = ("target", "to")`; `to` on any other type is 422.
- `TimingPause.start_id` is the user `pause` event that began the pause (null when a gap began it, and on pre-v5 or edited timings). `end_id` is the user `resume` that ended it (null when a gap resume or a stop ended it). The existing `id` keeps its meaning: the pause's owner at its end, which is a gap's stop id after a takeover.
- The OpenAPI diff is a new enum value and three optional fields. The generated clients and the request goldens (`recordRunEvent.move.json`) are regenerated.

### 3.3 Fold v5 (normative)

**Pass 1 (arrival)** gains one branch. It sits **after** the duplicate check and the frozen cut-off (`run_fold.py` `_arrival_pass`), like every other type:

```
pass 1 (arrival), for (i, e) in events:
    if e.id in seen: continue                      // duplicate (unchanged)
    seen[e.id] = e
    if frozen and i >= frozen.after: void(e, frozen.reason); continue   // unchanged: a move is frozen too
    ...
    if e.type == move:
        if e.target not in seen or seen[e.target].type not in (next, lap, pause, resume):
            void(e, no_target); continue           // permanent: a target not seen BEFORE the move never becomes one
        moves += e; continue                       // judged in pass 3
```

Target visibility is decided **at the move's arrival**, as for `reopen` and `remove` (timers2.md §3.4, "A reopen or remove before its target in arrival order"). Server-side, a move always arrives after its target: a device learns a target id only from the server or from its own queue, and §3.5's target wait orders the queue.

**Pass 2 (time)** is unchanged, apart from one piece of bookkeeping: provenance. Every folded pause records `start_by` and `end_by`:

| Edge | Recorded as |
| --- | --- |
| `start_by` | `user(P.id)` when an applied user `pause` set `paused_since`; `gap(S.id)` when a gap pause did (no pause was open). A gap that takes over an open user pause **doesn't change `start_by`**: it changes only the owner (`pause_id`), as today. |
| `end_by` | `user(R.id)` when an applied user `resume` ended it; `gap(R.id)` when a gap resume did; `stop(T.id)` when the terminal did; none while it is open. |
| `gap_edges` | Every in-range `S.at` and `R.at` of the role pairs whose gap pause isn't removed (the same filter as `gaps()`). |

The owner (`Pause.id`) is never used to find a move's target; `start_by` and `end_by` are.

**Pass 3 (retime)** runs after pass 2 and **before** the terminal closes the open segment. It works on **boundaries, not segments**: there is one instant per boundary, and every segment and pause is rebuilt from them.

```
pass 3 (retime):
  segment boundaries: b_1 … b_n = the openers (next or lap events) of segments 1 … n
                       (the closed segments, then the open one), each with its event id and instant
  b_0 = start.at (fixed);  b_end = terminal.at when the run is stopped, else none (fixed)
  pause edges:  for each folded pause P_j in time order (the closed ones, then the open one):
                  P_j.start  movable iff start_by is user(x); its target id is x
                  P_j.end    movable iff end_by   is user(y); its target id is y (no end while open)
  G = gap_edges (fixed)

  for m in moves, in arrival order:
    if m.target in removed, or m.target is a resume whose pause_id is in removed:
                                               void(m, deleted);  continue
    x = the movable boundary or edge whose target id == m.target
    if x is none:                              void(m, no_target); continue    // a stale or void tap, a gap's
                                                                               // edge, a resume that ended nothing
    (lo, hi) = window(x)
    if !(lo < m.to < hi) or m.to > m.at:       void(m, out_of_range); continue
    x.instant = m.to; apply(m)                 // later moves are judged against this instant

  region(x): x lies IN gap [S.at, R.at] iff S.at ≤ x ≤ R.at (inclusive: the tie order puts a user event at S.at
             after the gap pause and one at R.at before the gap resume, so both are inside); else it lies
             between two gaps (or a gap and the run's start or end).
  every gap is a wall, and overlapping gaps (equal-time stops, timers2.md §3.4) intersect:
  wall_lo(x) = max over all gaps of ( S.at if x is in that gap, else R.at if R.at < x, else -∞ )
  wall_hi(x) = min over all gaps of ( R.at if x is in that gap, else S.at if S.at > x, else +∞ )
  window(b_k):          lo = max(b_{k-1}, wall_lo(b_k))
                        hi = min(b_{k+1}, else b_end, else +∞; wall_hi(b_k))
  window(P_j.start):    lo = max(b_0, P_{j-1}.end if any, wall_lo(P_j.start))
                        hi = min(P_j.end if closed, b_end if stopped, wall_hi(P_j.start); else +∞)
  window(P_j.end):      lo = max(P_j.start, wall_lo(P_j.end))
                        hi = min(P_{j+1}.start if any, b_end if stopped, wall_hi(P_j.end); else +∞)
     P ranges over ALL folded pauses, gap pauses included, at their current (retimed) instants.

rebuild (from the final instants):
  segment k:      started_at = b_k (b_0 for k = 0); ended_at = b_{k+1}, or b_end for the last when stopped
  open segment:   started_at = b_n (the open segment's opener's instant)
  pauses:         [P_j.start, P_j.end) with the retimed edges; the open pause's paused_since = its retimed start
  then the terminal closes the open segment (unchanged). Each segment's paused_ms is its overlap with the
  closed pauses AND the open pause (`_overlap(..., open_pause=paused_since)`), and active_ms = length − paused_ms;
  totals, lap_count, labels and lap types come from the rebuilt segments, as today.
```

Properties, each pinned by a vector (§5.1):

- **One representation, both sides.** A segment boundary is one instant. Moving `b_k` changes segment `k − 1`'s end and segment `k`'s start together, so T2 (contiguity) holds by construction. T1, T3 (pauses inside the run and not overlapping), T4 and T5 (`paused_ms` is the overlap) hold because every window is strictly inside its neighbours and the run, and `paused_ms` is recomputed for every segment, closed and open. The server's `check_timing` (T1–T5) runs on every late merge, as today. The vectors assert T1–T5 on every stopped output, and the live clocks (`open.started_at`, the open segment's paused time) on every open one.
- **Order is preserved.** A move can't cross a neighbouring boundary of its kind, a gap edge, the run's start, its end, or the move's own `at` ("now" for a live run). So segments keep their order, **labels and lap types never change** (unlike remove, timers2.md §3.2), and `seg` indices mean the same before and after.
- **Gaps are walls.** No segment boundary or pause edge can be moved into, out of or across an un-removed gap. A boundary that already lies inside a gap (an offline lap tapped while the run was stopped elsewhere) can move only within it. A boundary exactly on a gap edge (`S.at` or `R.at`) is inside the gap, by the fold's tie order, so it too moves only within it. A removed gap is active time, and no wall.
- **Provenance decides what is movable.** A user pause that a gap took over (stop while paused, then reopen) keeps `start_by = user(P)`. Its start is movable, bounded above by the gap's `S.at`; its end is `gap(R)` and isn't movable. A pause that a gap began isn't movable at either edge (Remove or Edit times handle gaps). A user pause inside a removed gap, ended by the reopen, has a movable start and an immovable end. A `resume` that ended nothing (`not_paused`, `stale`) is `no_target`.
- **A move never affects `seg` checks.** Pass 2 runs on original instants, so a tap made offline by a device that hadn't seen the move is checked exactly as it would be without it.
- **Determinism (the M1-FOLD property, extended).** Moves are arrival-ordered edits, like `remove` and `reopen`. Given the arrival order of terminals, reopens, removes and moves relative to one another and to their targets, every arrival order of the taps gives the same state.
- **Strict windows.** `lo < to < hi`: a move never makes a zero-length segment or pause.
- **Moves of moves.** Every move targets the boundary's **original event**, never another move (a move whose target is a move is `no_target` in pass 1). Several moves of one boundary apply in arrival order, and each is judged against the instants that the moves before it left.
- **Removal wins.** A move whose target is removed (whether the remove arrives before or after the move) is void `deleted`, and so is a move of a resume whose pause is removed. Removing a moved lap merges it as usual.
- **A move that became invalid later** (a late tap from another device landed inside its window and is now the neighbour) is void `out_of_range` on the next fold. Effects are recomputed from scratch (timers2.md §3.4). As in §2.4, no notice reaches the moving device for an effect that changes after its ack; the boundary returns to its old instant at the next pull.
- **Out-of-scope targets:** `start` (moving the run's start changes `before_start` and the 7-day bound of every event), `stop` (the terminal, `captured_at`, and `after_stop` of later taps), `skip` (not a boundary), and gap edges. All are `no_target`. See Q3.

### 3.4 Server write path [server]

| Run state | A `move` |
| --- | --- |
| Open (running, paused) | Folded like any event. An applied move pushes a Live Activity `update`, like every applied event (`after_run_event`). The content state is recomputed whole, so a move of a closed pause that overlaps the open segment updates `paused_ms_in_seg` too. |
| Finishing | Merged into the run (run upsert), like `remove`. |
| Stopped, unedited, entry present | **Late merge**: the entry's `timing` is replaced, revision + 1, and **`edited` stays false**. Exempt from `after_stop`: moves never reach pass 2. Its `at` is later than the end by design, and the window bounds its `to`. |
| Stopped and edited | Void `run_edited` (the frozen cut-off, pass 1). |
| Entry deleted | Void `entry_deleted` (the frozen cut-off). |
| Discarded | Void `already_closed` (the frozen cut-off). |

Like `remove`, a `move` has **no 7-day bound on its `at`** (timers2.md §3.4, "remove has no 7-day bound"): it edits a stored run, and its `to` is inside the run. `_decide`'s precedence is unchanged. Per-event logging follows timers2.md §4.4, with `target` and `to`.

**MCP.** `run_action` gains `move` (`target` and `to` required; `at` is the stamp, default now). The `INSTRUCTIONS` timing paragraph gains: "`run_action` move with a lap, next, pause or resume event id and `to` retimes that boundary between its neighbours; labels don't change; a move into or across a stopped gap is void `out_of_range`."

### 3.5 Clients [ios] [pwa]

- **Fold ports.** `RunFold.swift` and `fold.ts` add the pass-1 branch, provenance and pass 3 from the vectors: `RunEventType.move`, `VoidReason.outOfRange`, `to` on the event DTOs, and `start_id`/`end_id` on `TimingPause` (decoded as plain optionals, not `@RequiredKey`).
- **Outbox.** A `move` is a `run.event` item. It **waits for the queued item its `target` names**, as `remove` does (timers2.md §5.5), and for a pending reopen of the run. No coalescing: two quick moves of one lap both go, and they apply in arrival order (Q4).
- **Live (an open run with a local run row).** Windows come from the local view's fold v5 (the same pass-3 `window`), and the queued move is folded into the local view, so the table and clocks show the new time at once.
- **From an entry (a stopped run).** The timing alone can't give exact windows: it has no gap edges for a takeover pause, and no void events. So **Move on an entry needs the run's events.** The client fetches `getRun` (the response carries `events`) when the entry detail opens online, and keeps it (iOS: the local run row; PWA: the query cache, persisted like the entry). The sheet's window and the projection are a local fold v5 of those events plus the queued move. The entry stays, with its timing re-projected locally and a pending mark on the section until the ack (as `remove`'s A14 projection, content-display.md §3.2). **Without the events (offline, and never fetched), Move is disabled**, with "Connect to move times." On the ack, the entry is refetched and the projection dropped; a void move shows its notice, and the old time returns.
- **Edit times holds back** while a move of the entry's run is queued, as it does for a remove (`holdsEditTimes`, `EntryActionsModel.swift:35-41`; PWA `pending`): saving times would void the move `run_edited`.
- **Notices** (timers2.md §9.3 additions): `out_of_range` → "Couldn't move that time: {topic}'s run changed." `deleted` on a move: silent. `no_target` on a move: "Couldn't move that: {topic}'s run changed."

### 3.6 Interactions

| Concern | Behaviour |
| --- | --- |
| **Ghosts and `seg`** | None: pass 2 is untouched, and pass 3 can't reorder boundaries (§3.3). |
| **Typed laps** | Types and labels are kept (the position doesn't change). |
| **Alerts** | Re-planned from the moved instants, with §2.4's policy: nothing fires late, and nothing fires twice. Phase B makes the fired record **move-proof on both platforms**. An alert is remembered by `(run, opener event id, alert key)` (the run's start for segment 0), not by `seg_started_at`. So moving the open segment's start later can't re-fire an alert that fired, and moving it earlier marks the alerts now at or before the confirm instant as fired (PWA), or doesn't schedule them (iOS). iOS gains that record in `RunAlerts` state (delivered notifications are not reliable after a clear), which also retires Phase A's `alert_floor`. |
| **Live Activity** | Every applied move pushes (§3.4), and the app updates its own activity from the local view. No content-state change. Test: a closed pause moved across the open segment's start changes `paused_ms_in_seg`, in the push and on the local activity. |
| **Multi-device** | Two devices moving the same boundary: arrival order, each judged against the previous one. A move and a remove of one lap: the remove wins (`deleted`). A move and Edit times: the edit wins (`run_edited`), as for remove. A late tap into a move's window: §3.3. |
| **Stats** | Read the entry's timing; moved times flow in at the late merge. |

### 3.7 Compatibility: api_level 2 → 3 (decided: D2)

`move` is a new `RunEventType` and `out_of_range` a new `VoidReason`. Every installed build decodes both strictly: iOS throws on an unknown event type or void reason (`RunDTO.swift:325`, `:364`). So **one `move` in a run would break every feed page and `getRun` on a v0.4.x iPhone**, and a v0.4.x fold would also disagree with the server about the moved run. By client-versions.md §2 this is a breaking change:

- `shared/api-level.json` → `api_level 3`, `min_client_level.ios = .web = 3`; `make api-level`, `make vectors`; in the **first Phase B server WP**.
- Effect on installed clients: a v0.4.x iPhone is refused with 426 and shows "Update required" (its queue is held and nothing is lost, client-versions.md §4.1); an open PWA tab reloads to the new bundle (client-versions.md §5.2). The user updates from TestFlight once.
- `compat/supported-clients.json`: drop the builds below level 3 (none can be checked against a level-3 server).
- **Fallback considered and rejected:** keep level 2 by having clients skip unknown event types and void reasons. That would need a level-3 build anyway to ship the tolerance, and a tolerant old fold would show the boundary at its old time while the server shows the new one. That is silently wrong data, which the bump exists to prevent.
- `CONTENT_STATE_VERSION` stays 1; APNs payloads don't change.

**Rollout (B7), in this order:**

1. **The web bundle first.** The PWA is its own image (`frontend/Dockerfile`, nginx). Deploy the v0.5.0 `frontend` image **before** the `backend` image (or both in one `up -d` that starts `frontend` first). Then an already-open old tab that gets its first 426 reloads (client-versions.md §5.2, steps 2–3) onto the new bundle, never onto the old one.
2. **Then the backend** (the migration and the level-3 minimum).
3. **Then the TestFlight build**, from the same tag. Between steps 2 and 3, the iPhone shows "Update required" for minutes and keeps its queue.

Recovery: if the order slips and an old tab reloads before the new bundle is served, the reload guard (client-versions.md §5.2, step 4) stops a loop and shows the blocking overlay with Reload. The user reloads once the frontend is up. Old Live Activities: from step 2, the planner sends nothing to a token registered below level 3 (client-versions.md §3.4). The old build's own activity keeps ticking from its local view (it can't sync anyway). After the update, the app re-registers its tokens at level 3 and the pushes resume. Tests: B2 adds pytest cases checking that a level-2 client's `recordRunEvent` (a `lap` and a `move`) gets 426 with nothing written, and that a level-2 Live Activity token gets no update for an applied move. B4 re-runs the PWA's reload path, client-versions.md V10.

## 4. UX

### 4.1 The adjust-time sheet (shared by both phases)

One component per platform: iOS `QuickrUI/Components/AdjustTimeSheet.swift`, PWA `components/runs/AdjustTimeSheet.tsx`. Inputs: `title`, `anchor` (the current instant of the boundary, or "now" for a new tap, frozen when the sheet opens), `range` (`lo`, `hi`), `steps`, a `preview(t) -> String` line, and `onConfirm(t)`.

```
┌────────────────────────────────────────────┐
│ Lap earlier…                  Start Rest 2 │   title + what the tap opens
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

- **Readout** shows the offset from the anchor ("30 s ago" for a new tap, "+0:12" / "−0:30" for a move) and the clock time with seconds.
- **Chips** step from the current value. A chip that would leave the range is disabled, and the value clamps to `range` (the scrubber's ends). (Decision D4.) Live "…earlier": −5 s, −10 s, −30 s, −1 min, −5 min. Move: −30 s, −10 s, −5 s, +5 s, +10 s, +30 s, and ±1 min in a second row.
- **Fine stepper** ±1 s. **Scrubber** (iOS `Slider`, PWA `<input type="range">`) over the whole range, at 1 s resolution, with haptic ticks every 10 s on iOS.
- **The value starts at the anchor**, and Confirm is **disabled at the anchor** (nothing to backdate or move). Confirm names the result ("Lap 0:30 ago", "Move to 14:02:31").
- The sheet doesn't tick: the range and anchor are frozen at open, so the value under the finger never drifts. For a live tap, `hi` is the instant the sheet opened, so confirming 20 s later still records "30 s before I opened it". The check is re-run on confirm (§2.2).
- **Accessibility.** The scrubber is adjustable (VoiceOver increment/decrement 1 s; the PWA's range input has `aria-valuetext` "30 seconds ago, 14:02:31"). Chips are buttons with full labels ("5 seconds earlier"). Dynamic Type: chips wrap to two rows at accessibility sizes.

| Element | iOS `accessibilityIdentifier` | PWA `data-testid` |
| --- | --- | --- |
| Sheet | `adjustTime` | `adjust-time` |
| Readout | `adjustTime.value` | `adjust-time-value` |
| Preview line | `adjustTime.preview` | `adjust-time-preview` |
| Chip (signed seconds) | `adjustTime.step.-30`, `.+10` | `adjust-step--30`, `adjust-step-+10` |
| Fine −1 s / +1 s | `adjustTime.minus`, `.plus` | `adjust-minus`, `adjust-plus` |
| Scrubber | `adjustTime.scrubber` | `adjust-scrubber` |
| Confirm / Cancel | `adjustTime.confirm`, `.cancel` | `adjust-confirm`, `adjust-cancel` |
| Changed-elsewhere note | `adjustTime.changed` | `adjust-changed` |

### 4.2 Live (run screen and run panel)

**Phase A, the "…earlier" entry points** (Decision D3: both of these):

1. **Overflow menu** (discoverable). iOS `run.menu` gains, first, "Lap earlier…" (`run.lapAt`), or "Next earlier…" (`run.nextAt`) while a step is open, and "Pause earlier…" (`run.pauseAt`) while running. The PWA's "More" sheet gains the same items: `run-lap-at`, `run-next-at`, `run-pause-at`. They are disabled when the range is empty ("Nothing to backdate yet").
2. **Long-press** on the primary button when it is Lap or Next, and on Pause (fast). iOS: a `contextMenu` on `run.primary` / `run.pause` with the one item, which opens the sheet. The plain tap is unchanged, so the hero button stays a single, safe target. PWA: a 500 ms pointer press on `run-primary` / `run-pause` opens the sheet directly (`contextmenu` is suppressed on that button). A short tap is unchanged, and a long press never also taps.

active-surfaces.md §2.2's "no duplication" rule is respected: "Lap earlier…" is a different action from Lap.

**Phase B, moving a live boundary** (Decision D5: tappable rows): every closed row of the live table (`run.step.lap.<n>`, step rows that are done, and pause rows) becomes tappable, with a chevron, and opens a **boundary sheet**: "Rest 2 started at 14:02:31", with **Move…** (the adjust-time sheet over that boundary's window) and **Remove…** (the existing confirm, now also live). The open segment's row moves its **start** ("Started late? Move the start of Rest 2"). Rows whose boundary isn't movable (§3.3: a gap's edges, the run's start) show no Move. This amends active-surfaces.md §2.1, "The table contains **no buttons**": rows are navigation, not controls, and none duplicates a control. Ids: the row `run.step.lap.<n>` keeps its id and gains the `.isButton` trait; the sheet is `run.boundary`, with actions `run.boundary.move` and `run.boundary.remove`. PWA: `data-testid="run-row-<i>"`, `run-boundary-move`, `run-boundary-remove`.

### 4.3 After the run (entry detail)

- **Phase B, per-row Move.** Each segment row except the first, and each pause row with a movable edge, gains **Move…** next to Remove: on iOS as a second trailing swipe action and in the row's context menu; on the PWA as an `IconButton` "Move" (`clock` icon). It opens the adjust-time sheet over the boundary's window (from the run's events, §3.5). A pause row first opens a two-choice sheet ("Move start" / "Move end", each shown only when that edge is movable, i.e. `start_id` / `end_id` is non-null). Ids: `entry.timing.move.<i>`, `entry.timing.pause.move.<j>` / PWA `entry-timing-move-<i>`, `entry-timing-pause-move-<j>`. They are disabled by the same rules as Remove (pre-v2 null ids, pending, edited), and while the run's events aren't available offline (§3.5).
- **Draggable boundaries: not now.** A timeline with drag handles is costly to build twice, hard to make accessible and imprecise on a phone at second resolution. The steppers cover it. (Q2.)
- **Edit times stays**, relabelled **"Edit all times…"**, for what Move can't do: add a pause, change a segment's step, move the start or the end. iOS gains the PWA's warning in the sheet ("Resume and late taps stop working once you save."), and both show it before the first save. It moves **up**, beside Resume run, so it is reachable without scrolling past the rows. These are copy and placement changes, and they ride in Phase A (A2/A3).

## 5. Tests

### 5.1 Shared vectors

**Phase A** (no fold generator version change, only new cases; the fold is v4):

- `run-fold-vectors.json` new cases: `lap-backdated-applies` (a lap 30 s before now, after a pause; `seg` = the open index; the open lap starts at `t`), `lap-backdated-typed` (tiktok: the backdated lap is "Rest 2"), `lap-backdated-crosses-pause` (the pause's time splits between the two segments), `lap-backdated-below-floor-skip-stale` (why `skip` is in the floor), `lap-backdated-in-ghost-window-stale` (why lap removes are), `lap-backdated-two-devices` (both arrival orders: the earlier by `at` applies, and the other device's previously applied lap is `stale`), `next-backdated-remote-skip-stale`, `pause-backdated-spans-lap`, `pause-backdated-unseen-resume-stale`, `next-backdated` and `backdated-then-queued-lap` (the same device's next ordinary lap, `seg = k + 1`, in both arrival orders).
- A new `run-backdate-vectors.json` (generator `backend/tests/test_run_backdate_vectors.py`, reference `backend/app/services/run_backdate.py`). Inputs: `kind`, the timer, a local view's events in arrival order (server and queued, any effects) and `now`. Outputs: `floor` (or null when nothing can be backdated) and a list of checks `{at, ok, reason}`, where `reason` names the failed condition of §2.2: `not_offered`, `range`, `not_applied`, `effect_changed`, `segment_owner` or `pause_owner`. Cases: plain; with a skip; with pause/resume (lap ignores them, pause doesn't); with a void stale lap; with a void `already_paused` pause and its resume; with a remove of an applied lap (the ghost window), of a pause, and of a reopened stop; with a reopen (a gap), and a pause open across stop/reopen; with a void future-dated event (not in the floor); with an applied future-dated lap (an empty range); `backdate-future-stale-lap-empty` and `backdate-void-resume-in-floor` (the accepted conservatism); `backdate-past-seven-days` (the cap); queued events only; paused (lap allowed, pause not offered); stopped (nothing offered). Every case carries the three in-range checks of the sufficiency property and at least one `t ≤ floor` check that fails for the documented reason.

**Phase B** (`GENERATOR_VERSION 4 → 5`, fold v5):

- Windows and basics: `move-lap-earlier`, `move-lap-later`, `move-lap-out-of-range-before-previous`, `move-lap-out-of-range-after-next`, `move-lap-beyond-own-at` (live "now"), `move-lap-equal-to-neighbour-out-of-range` (strict), `move-open-segment-start`, `move-next-step-boundary`, `move-pause-start`, `move-pause-end`, `move-open-pause-start`, `move-lap-across-pause` and `move-closed-pause-across-open-segment-start` (`paused_ms` of both segments, and the open clock).
- Gaps and provenance: `move-lap-into-gap-out-of-range`, `move-lap-across-gap-out-of-range` (both directions), `move-lap-inside-gap-stays-inside`, `move-lap-at-gap-stop-edge-stays-inside` and `move-lap-at-gap-reopen-edge-stays-inside` (a lap at exactly `S.at` / `R.at`, moved both ways), `move-lap-overlapping-gaps` and `move-lap-shared-gap-edge` (two gaps: every edge is a wall), `move-lap-across-removed-gap-applies`, `move-pause-into-gap-out-of-range`, `pause-open-across-stop-reopen` (the start is movable up to `S.at`; the end is `no_target`), `move-gap-pause-start-no-target`, `move-gap-edge-no-target`, `move-user-pause-in-removed-gap` (the start is movable; the end is `no_target`) and `timing-pause-start-end-id`.
- Arrival and frozen: `move-before-target-no-target` (permanent, even after the target arrives), `move-twice-in-order`, `move-second-judged-after-first`, `move-of-move-no-target`, `move-then-remove-deleted`, `remove-then-move-deleted`, `move-resume-of-removed-pause-deleted`, `move-stale-lap-no-target`, `move-start-no-target`, `move-stop-no-target`, `move-then-late-tap-in-window-out-of-range`, `move-offline-tap-seg-unaffected`, `move-on-stopped-run-late-merge`, `frozen-move-run-edited`, `frozen-move-entry-deleted` (the cut-off applies to a move as to any event) and `move-typed-laps-keep-labels`.
- Every Phase B stopped output asserts T1–T5; every open output asserts `open.started_at` and the open segment's paused time.
- `live-activity-vectors.json`: `update_moved_open_segment` and `update_moved_closed_pause_into_open_segment`.

### 5.2 Host tests

| Suite | Phase | What |
| --- | --- | --- |
| `backend/tests/test_run_fold_vectors.py`, property test | A, B | The new cases. B: the M1-FOLD property with moves arrival-ordered like removes, and T1–T5 on random moves. |
| `backend/tests/test_run_backdate_vectors.py` | A | Generates and checks `run-backdate-vectors.json`. A property test: over random runs, a `t` in range always passes the check. |
| `backend/tests/test_runs_api.py` | A, B | A: a backdated lap over REST applies (no refusal). B: `move` live, finishing, late merge (revision + 1, `edited` false), edited → `run_edited`, a deleted entry, discarded, 422 without `to` or `target`, 409 replay with another `to`, and an LA update for every applied move with the full content state. |
| `backend/tests/test_mcp_*.py` | A, B | A: a backdated `run_action lap` above the floor applies; one below it, or one that changes an event, is refused and **nothing is stored**. B: `run_action move`. |
| `backend/tests/test_client_versions.py` | B | The levels from the file; a level-2 client's `lap` and `move` get 426 with nothing written; a level-2 LA token gets no update. |
| QuickrCore `RunFoldVectorTests`, `RunBackdateVectorTests`, `RunClockTests` | A, B | The vectors; `stamp` is unchanged for ordinary taps. |
| QuickrData `RunWritesTests`, outbox tests | A, B | A: `tap(.lap, at:)` skips the clamp and enqueues with `seg = open.index`; a value that fails the check is refused and nothing is queued. B: a move waits for its target and for a pending reopen; projection from an entry; `holdsEditTimes`. |
| QuickrData `RunAlertPlanTests` | A, B | A: a backdated lap plans no alert at or before now; `alert_floor` for pause. B: the fired record; a later move doesn't re-fire. |
| QuickrUI `AdjustTimeModelTests` | A | Clamping, chip enablement at the edges, the readout text, the frozen anchor, Confirm disabled at the anchor. |
| PWA `runFold.vectors.test.ts`, `backdate.vectors.test.ts`, `kinds.test.ts`, `alerts.test.ts`, `AdjustTimeSheet.test.tsx`, `RunPanel.test.tsx`, `TimingSection.test.tsx` | A, B | The same, on the PWA. `RunPanel`: "Lap earlier…" sends `lap` with the chosen `at` and `seg`; a long press opens the sheet and doesn't tap; past alerts are recorded as fired. B: a row tap opens the boundary sheet; entry Move sends `move`; the move-proof fired keys. |

### 5.3 UI tests (simulator, iOS) and PWA component tests

Per the repo's rules: type once and assert (no retries), one result bundle per run, and build-for-testing before the simulator slot.

- **A:** `RunUITests` lap-at cases. Start a stopwatch run on the fake server (`UITestRuns`), open `run.menu` → `run.lapAt`, tap `adjustTime.step.-30`, assert that `adjustTime.value` reads "30 s ago", and confirm; assert that `run.step.lap.1` exists and `run.segment` reads at least "0:30". Then the long-press path on `run.primary` opens `adjustTime`, and Cancel leaves the run unchanged.
- **B:** `RunUITests` move cases. Lap twice, tap `run.step.lap.1`, `run.boundary.move`, `adjustTime.step.-10`, and confirm; assert that the row's duration grew by 10 s and the next one shrank. `EntriesTests`: open a stopped timed entry, tap `entry.timing.move.1`, `adjustTime.step.+5`, and confirm; assert the durations, and that `entry.resume` is still shown (not edited).
- **PWA:** the same flows as vitest + Testing Library tests (the repo has no Playwright suite). The evidence screenshots come from a headless script against a local server with `/api/v1/` mocked.

### 5.4 Device checks (not automatable)

The lock-screen Live Activity after "Lap earlier…" and after a move of the open lap (the segment timer jumps); an alert pending for the moved lap fires at the new instant, and one that has already fired doesn't fire again.

## 6. Work packages

Estimates: **S** ≈ half a day, **M** ≈ 1–2 days for one agent. Pools: **be** (backend), **host** (QuickrKit host tests), **sim** (simulator), **fe** (PWA).

```
Phase A (api_level 2, v0.4.2: backend + frontend images and a TestFlight build)

  A1 BACKDATE-CORE ──┬──► A2 IOS-AT ───┐
                     ├──► A3 PWA-AT ───┼──► A5 RELEASE-A
                     └──► A4 MCP+DOCS ─┘

Phase B (api_level 3, v0.5.0)

  B1 FOLD-V5 ──► B2 SERVER-MOVE ──┬──► B3 IOS-PORT ──► B5 IOS-MOVE-UI ──┐
                                  └──► B4 PWA-PORT ──► B6 PWA-MOVE-UI ──┼──► B7 RELEASE-B
  A2 ─────────────────────────────────────────────────► B5             │
  A3 ─────────────────────────────────────────────────► B6             │
  B8 DOCS-B ───────────────────────────────────────────────────────────┘
```

| WP | Pool | Est | Depends on | Scope |
| --- | --- | --- | --- | --- |
| A1 BACKDATE-CORE | be + host + fe | S | — | `run_backdate.py` (floor + check), `run-backdate-vectors.json` and its generator, the Phase A fold cases (no generator bump), QuickrCore `RunBackdate`, the PWA's `backdate.ts`, vector tests on all three, the sufficiency property test. |
| A2 IOS-AT | host + sim | M | A1 | `AdjustTimeSheet` + model, `RunWrites.tap(at:)`, menu items and long-press on `run.primary`/`run.pause`, the re-check on confirm, `alert_floor`, the Edit times relabel/warning/position, `RunUITests` lap-at cases, screenshots. |
| A3 PWA-AT | fe | M | A1 | `AdjustTimeSheet.tsx`, `useRunActions.tap({at})`, "More" items and long-press, the fired record for past alerts, `alert_floor`, the Edit times relabel/warning/position, tests, screenshots. |
| A4 MCP+DOCS | be | S | A1 | MCP `run_action`: `check_backdate` for an earlier `at`, the error texts and the description; tests. Amend timers.md §5.1(4) and active-surfaces.md §2.2/§6.1 (menu items). |
| A5 RELEASE-A | — | S | A2, A3, A4 | The v0.4.2 tag: the backend image (MCP), the frontend image, TestFlight. No level change; the device checks of §5.4 for Phase A. |
| B1 FOLD-V5 | be | M | (A merged) | `run_fold.py`: the pass-1 branch, provenance, pass 3 and the rebuild, `out_of_range`, `Event.to`, `TimingPause.start_id/end_id`, vectors v5 and the LA cases, property tests (M1-FOLD with moves, T1–T5). |
| B2 SERVER-MOVE | be | M | B1 | **The api_level bump (2 → 3)**, the migration `to_at`, `RunEventIn/Out.to`, `_REQUIRED_FOR`, `_replay`, the late-merge rules, the LA push test, MCP `move` + instructions, OpenAPI + goldens, the compat list, level-2 refusal tests. |
| B3 IOS-PORT | host | M | B1, B2 | `RunFold.swift` v5, DTOs (`to`, `start_id`/`end_id`, the new enum cases), the outbox target wait, the run-events cache for entries, projection, `holdsEditTimes`, notices, the move-proof fired-alert record (retires `alert_floor`). |
| B4 PWA-PORT | fe | M | B1, B2 | `fold.ts` v5, the generated client, `kinds.ts` `waitsFor`, the `getRun` cache for entries, projection, notices, move-proof fired keys, the V10 re-run. |
| B5 IOS-MOVE-UI | sim | M | B3, A2 | Tappable live rows and the boundary sheet (Move, live Remove), entry-detail Move, `RunUITests` move cases, the `EntriesTests` move flow. |
| B6 PWA-MOVE-UI | fe | M | B4, A3 | The same on the PWA. |
| B7 RELEASE-B | — | S | B5, B6, B8 | v0.5.0-rc1 → v0.5.0; the rollout order of §3.7 (frontend image, backend, TestFlight); the device checks (§5.4). |
| B8 DOCS-B | — | S | B2 | A timers2.md banner pointing here for fold v5; content-display.md §3.2 (Move beside Remove), active-surfaces.md §2.1 (rows tappable), the client-versions.md level history. |

Critical paths: Phase A is A1 → A2 → A5, about 2–3 days. Phase B is B1 → B2 → B3 → B5 → B7, about 6–8 days. The fe chain (B4 → B6) runs beside it.

## 7. Decisions (taken by the user, 2026-11-29)

| # | Question | Decision |
| --- | --- | --- |
| D1 | Scope | **Phase A now, then Phase B** (option (c)). |
| D2 | Is an api_level bump to 3 acceptable for Phase B? | **Yes**: one forced TestFlight update and PWA reload, at v0.5.0. |
| D3 | Live gesture for "Lap earlier…" | **A menu item plus a long-press on Lap/Next/Pause.** |
| D4 | Step sizes | **The recommended set.** Live: −5 s, −10 s, −30 s, −1 min, −5 min, ±1 s, scrubber. Move: ±5 s, ±10 s, ±30 s, ±1 min, ±1 s, scrubber. |
| D5 | Live rows tappable (to Move and Remove during a run) | **Yes**, amending "the table has no buttons". |

## 8. Open questions

- **Q1** Should "Lap earlier…" remember the last offset used (pre-select −30 s next time)? Default: no; the chips are one tap.
- **Q2** A draggable timeline on the entry detail: defer until the stepper sheet has been used.
- **Q3** "Stop earlier…", moving a run's start or stop, and checking MCP's explicit `at` for the other kinds. These are wanted eventually ("I forgot to stop"). A backdated stop is free on the wire but voids this device's own later taps with notices, and moving `start` changes `before_start` for every event. A follow-up spec.
- **Q4** Coalescing unsent moves of one target in the outbox (§3.5). Default: no.

## 9. Review resolution (Codex r1, `reviews/lap-move-codex-r1.md`)

| # | Finding | Resolution |
| --- | --- | --- |
| 1 | P1: pass 3 can move a lap into a gap | Fixed. Gap edges bound every window ("Gaps are walls", §3.3). Vectors for into and across in both directions, inside a gap, and a removed gap. |
| 2 | P1: pause edge identity after a reopen | Fixed. Pass 2 records `start_by`/`end_by` provenance, and only user edges are movable. `Pause.id` is never used for targeting. `TimingPause.start_id/end_id`. Vectors for a takeover and for removed gaps. |
| 3 | P1: moves bypass the frozen cut-off and target arrival | Fixed. The pass-1 branch sits after the duplicate and frozen checks. Target visibility is decided at arrival, and `no_target` is permanent. Vectors for both, and for frozen moves. |
| 4 | P1: the floor doesn't preserve event meaning | Fixed. The no-change check (§2.2) is the normative guard (effects, reasons, segment and pause owners). The guarantee is stated precisely: time moves, meaning doesn't. Void pauses are in the floor and the vectors. |
| 5 | P2: the floor is too restrictive; the MCP guidance is wrong | Fixed in part, rest accepted. The floor counts applied events, and only the void reasons that depend on state; it stays deliberately conservative (§2.2), and that is documented and pinned. MCP runs the same check for every explicit earlier `at`, refuses without storing, and names the reason (§2.4). |
| 6 | P2: multi-device and outbox understated | Fixed. §2.4 "Multi-device" and "…its effects on the devices": retroactive `stale`, the kinds affected, no notices, reconciliation. Vectors in both arrival orders. |
| 7 | P2: retiming must update both sides and the open pause | Fixed. Pass 3 retimes boundaries, then rebuilds segments and pauses; the overlap includes the open pause; T1–T5 and the live clocks are asserted. |
| 8 | P2: an entry-only projection can't compute windows | Fixed. Move on an entry uses the run's events (`getRun`, cached) and is disabled without them; the projection is a local fold v5. |
| 9 | P2: the alert and LA claims | Fixed. An explicit alert policy (no late fire, no double fire), handling the PWA's 30 s catch-up; `alert_floor` for Pause at…; move-proof fired keys in B. Every applied move pushes the full content state. |
| 10 | P2: the rollout is incomplete | Fixed. §3.7 rollout: the frontend image first, then the backend, then TestFlight; recovery; old LA tokens; level-2 refusal tests. |
| 11 | P3: test plan and DAG gaps; A5's "no server deploy" | Fixed. §5 lists the provenance, arrival, frozen, T1–T5, effect-change and rollout cases. A4 carries the MCP server change, and A5 deploys the backend. |

### Codex r2 (`reviews/lap-move-codex-r2.md`)

| #   | Finding                                                    | Resolution                                                                                                                         |
| --- | ---------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| 1   | P1: the range ignores the seven-day cap                    | Fixed. The range's top is `min(now, start.at + 7 days)` (§2.2); vector `backdate-past-seven-days`.                                 |
| 2   | P1: a boundary exactly on a gap edge can cross the gap     | Fixed. `region`, `wall_lo` and `wall_hi` (§3.3): an edge instant is inside the gap by the tie order; vectors at both edges.         |
| 3   | P2: conditions 5–6 need identities the fold doesn't expose | Fixed. Conditions 5–6 are restated over `RunState`'s existing fields (segment boundaries, `open`, `pauses`, `paused_since`).       |
| 4   | P2: the pause floor can exclude safe times                 | Accepted and documented ("Deliberately conservative", §2.2), with vectors.                                                          |
| 5   | P2: MCP skips the check after the latest event             | Fixed. MCP checks every explicit `at` earlier than the server's now; `alert_floor` isn't applied there, and that is documented.   |
| 6   | P2: the alert policy doesn't cover other devices           | Fixed by narrowing: the guarantee is the originating device's; "Alerts on other devices" (§2.4) states the rest and Phase B's fix. |

### Codex r3 (`reviews/lap-move-codex-r3.md`): no P0/P1

| #   | Finding                                            | Resolution                                                                                                  |
| --- | -------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| 1   | P2: the alert MUST contradicts the remote exceptions | Fixed. The MUST is qualified to the originating device and points at the exceptions.                        |
| 2   | P2: overlapping gaps make the walls ambiguous       | Fixed. `wall_lo`/`wall_hi` take every gap into account (an intersection); two vectors.                     |
| 3   | P2: the owner argument for 5–6 is asserted, not shown | Fixed. §2.2 states why the floor and conditions 3–6 pin the open owners; two vectors.                       |

## Traceability

| Requirement (user's words) | Where |
| --- | --- |
| "move the lap points any amount forward or back" | §3 (move), §4.2, §4.3 |
| "during a live session … forgot to press lap … 30 s ago" | §2 (Lap at…), §4.2 |
| "or post hoc" | §3.4 late merge, §4.3 |
