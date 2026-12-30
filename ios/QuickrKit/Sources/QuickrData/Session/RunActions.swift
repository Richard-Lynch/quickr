import Foundation
import Observation
import QuickrCore

/// The taps of the app's run surfaces, the home tile and the run screen (timers.md §11.1, §11.2):
/// each goes through the write façade (`RunWrites`, via the session), with two guards against a
/// double tap reading as two different actions.
///
/// - **Cooldown.** After a tap on a topic's run controls, Start included, every other tap on that
///   topic within `cooldown` (450 ms) is ignored. The buttons change under the finger ("Start"
///   becomes "Next: Shower", "Next: Teeth" becomes Stop on the last step), so a second tap would
///   otherwise land on a different control than the one the user meant. One open run per topic,
///   so the topic keys it: the new run of a Start is covered too.
/// - **Expect.** Each tap carries what the control showed (`RunTapExpect`), captured at render; a
///   tap whose target has moved since (it went stale behind an earlier queued one) enqueues
///   nothing (`RunTapTarget.expect`).
/// - **Reopen, remove, revert** (timers2.md §3.4) share the cooldown: Resume replaces Start under
///   the finger, and Revert sits where Discard was.
///
/// Shared by every tile and run screen (it lives in the app environment), so the cooldown holds
/// across a re-render and across screens.
@MainActor @Observable
public final class RunActions {
    /// The window after a tap in which the topic's other taps are ignored.
    public static let cooldown: Duration = .milliseconds(450)

    /// What Stop leads to.
    public enum StopOutcome: Sendable, Hashable {
        /// The version has questions, or they aren't known: open the answers form (§11.2).
        case details(runId: String)
        /// No questions: the stop made the entry. `totalMs` is the run's active time at the tap.
        case saved(topicName: String, totalMs: Int)
    }

    /// The façade's calls, then a flush: `AppSession.startRun` and `tapRun`.
    public struct Writer: Sendable {
        public var start: @Sendable (TopicRef, Int) async throws -> RunStartResult
        public var tap: @Sendable (RunTapType, String, RunTapTarget) async throws -> OutboxEnqueueResult?
        /// A backdated lap, next or pause at an instant (`AppSession.backdateRun`, lap-move.md
        /// §2.3); throws `RunBackdate.Refused` when the no-change check fails.
        public var backdate: @Sendable (RunBackdate.Kind, String, Int) async throws -> OutboxEnqueueResult?
        /// A move of `(runId, target, to)` (`AppSession.moveRun`, lap-move.md §3.5); throws
        /// `RunMoveRefused` when nothing was enqueued.
        public var move: @Sendable (String, String, Int) async throws -> OutboxEnqueueResult

        public init(
            start: @escaping @Sendable (TopicRef, Int) async throws -> RunStartResult,
            tap: @escaping @Sendable (RunTapType, String, RunTapTarget) async throws -> OutboxEnqueueResult?,
            backdate: @escaping @Sendable (RunBackdate.Kind, String, Int) async throws -> OutboxEnqueueResult? = {
                _, _, _ in throw RunBackdate.Refused(.notOffered)
            },
            move: @escaping @Sendable (String, String, Int) async throws -> OutboxEnqueueResult = { _, _, _ in
                throw RunMoveRefused(.noTarget)
            }
        ) {
            self.start = start
            self.tap = tap
            self.backdate = backdate
            self.move = move
        }
    }

    /// What a backdated tap did (lap-move.md §2.2's re-check on confirm).
    public enum BackdateOutcome: Sendable, Hashable {
        /// Enqueued (the outbox's result).
        case enqueued(OutboxEnqueueResult)
        /// The local view changed since the sheet opened, and the check refused the instant:
        /// nothing was enqueued.
        case refused(RunBackdate.Refused)
        /// Nothing was enqueued for another reason: no store, or the write failed (`lastFailure`).
        case failed
    }

    /// What a move did (lap-move.md §3.5, the sheet's confirm).
    public enum MoveOutcome: Sendable, Hashable {
        case enqueued(OutboxEnqueueResult)
        /// Nothing was enqueued: the target can't move there now (the view changed since the sheet
        /// opened), or an entry's run events aren't here.
        case refused(RunMoveRefused)
        /// Nothing was enqueued for another reason: no store, or the write failed (`lastFailure`).
        case failed
    }

    /// The topics (lowercase ids) with a tap being written.
    public private(set) var busyTopics: Set<String> = []
    /// The last tap that failed to be written (not one the server refused later), until the next.
    public private(set) var lastFailure: String?

    @ObservationIgnored private let writer: () -> Writer?
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let cooldown: Duration
    /// When each topic's controls were last tapped.
    @ObservationIgnored private var lastTap: [String: ContinuousClock.Instant] = [:]

    /// - Parameter writer: the active session's writer, read at each tap; nil before a store is
    ///   bound (the tap does nothing).
    public init(
        writer: @escaping () -> Writer?, cooldown: Duration = RunActions.cooldown,
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.writer = writer
        self.cooldown = cooldown
        self.now = now
    }

    /// A tap on `topicId`'s controls is being written: its controls wait, other topics' don't.
    public func isBusy(_ topicId: UUID) -> Bool { busyTopics.contains(topicId.wireString) }

    /// Whether a tap on `topicId`'s controls now is inside its cooldown; if not, it starts one.
    func coolingDown(_ topicId: String) -> Bool {
        let topicId = topicId.lowercased()
        let at = now()
        if let last = lastTap[topicId], at - last < cooldown { return true }
        lastTap[topicId] = at
        return false
    }

    /// A tap from a surface that writes on its own (a Live Activity button, timers.md §10.3): true,
    /// starting a cooldown, unless it falls inside the topic's, shared with the app's controls.
    /// Its Pause becomes Resume under the finger, so a double tap must not undo itself.
    public func admits(topicId: UUID) -> Bool { !coolingDown(topicId.wireString) }

    /// Start (idle tile or screen): a run pinned to `version`, the topic's current one. Nil when
    /// ignored (cooldown) or the write failed.
    @discardableResult
    public func start(topic: TopicRef, version: Int) async -> RunStartResult? {
        guard !coolingDown(topic.id), let writer = writer() else { return nil }
        return await guarded(topic.id) { try await writer.start(topic, version) }
    }

    /// One tap on `run`'s controls (Next, Lap, Skip, Pause, Resume). `expect` is what the control
    /// showed. Nil when ignored or nothing was enqueued.
    @discardableResult
    public func tap(_ type: RunTapType, run: LocalRun, expect: RunTapExpect) async -> OutboxEnqueueResult? {
        guard !coolingDown(run.topicId.wireString), let writer = writer() else { return nil }
        return await guarded(run.topicId.wireString) { try await writer.tap(type, run.id, .expect(expect)) } ?? nil
    }

    /// Stop: ends the clock at the tap, without answers (§3.6). Then the answers form if the
    /// run's version has questions or they aren't known, else "Saved". Nil when ignored or
    /// nothing was enqueued.
    public func stop(run: LocalRun, topicName: String, expect: RunTapExpect) async -> StopOutcome? {
        guard !coolingDown(run.topicId.wireString), let writer = writer() else { return nil }
        guard
            let result = await guarded(run.topicId.wireString, { try await writer.tap(.stop, run.id, .expect(expect)) })
                ?? nil,
            case .appended(let item) = result
        else { return nil }
        if run.hasQuestions != false { return .details(runId: run.id) }
        let at = (try? item.runEventPayload()).flatMap { RunInstant.parse($0.event.at) } ?? run.state.startedAt
        return .saved(topicName: topicName, totalMs: RunPresentation.activeMs(run.state, now: at))
    }

    /// "Lap earlier…", "Next earlier…", "Pause earlier…" (lap-move.md §2): a `kind` tap on `run`
    /// at `at` (server clock), after the sheet's confirm. Not cooled down (it follows a
    /// confirmation, never a double tap), but the topic is busy while it is written.
    public func backdate(_ kind: RunBackdate.Kind, run: LocalRun, at: Int) async -> BackdateOutcome {
        guard let writer = writer() else { return .failed }
        let topicId = run.topicId.wireString
        busyTopics.insert(topicId)
        defer { busyTopics.remove(topicId) }
        do {
            let result = try await writer.backdate(kind, run.id, at)
            lastFailure = nil
            return result.map(BackdateOutcome.enqueued) ?? .failed
        } catch let refused as RunBackdate.Refused {
            return .refused(refused)
        } catch {
            lastFailure = String(describing: error)
            return .failed
        }
    }

    /// Move… (lap-move.md §3.5, §4.2, §4.3): a boundary or pause edge of the run `runId` routes to,
    /// or of its entry, retimed to `to` (server clock) after the sheet's confirm. `target` is the
    /// `RunMoveTarget`'s. Not cooled down (it follows a confirmation), but the topic is busy while
    /// it is written.
    public func move(runId: String, topicId: UUID, target: String, to: Int) async -> MoveOutcome {
        guard let writer = writer() else { return .failed }
        let topic = topicId.wireString
        busyTopics.insert(topic)
        defer { busyTopics.remove(topic) }
        do {
            let result = try await writer.move(runId, target, to)
            lastFailure = nil
            return .enqueued(result)
        } catch let refused as RunMoveRefused {
            return .refused(refused)
        } catch {
            lastFailure = String(describing: error)
            return .failed
        }
    }

    /// The hold pad's laps: `count` Lap taps on `run`, one after the other, each against the local
    /// view as the one before left it (`.current`). Not cooled down: a press, a slide and a lift
    /// are deliberate and can follow within the cooldown; it does start one, so a button tap right
    /// after is still guarded. Returns how many were enqueued; it stops at the first that wasn't.
    @discardableResult
    public func padLaps(_ count: Int, run: LocalRun) async -> Int {
        guard count > 0, let writer = writer() else { return 0 }
        let topicId = run.topicId.wireString
        lastTap[topicId.lowercased()] = now()
        var done = 0
        for _ in 0..<count {
            let result = await guarded(topicId) { try await writer.tap(.lap, run.id, .current) } ?? nil
            guard result != nil else { break }
            done += 1
        }
        return done
    }

    // MARK: - Reopen, remove, revert (timers2.md §3.4, §5.3)

    /// Resume run (a reopen) of the run `runId` routes to, or of its entry when the run isn't in
    /// the view (a tile's or toast's "Resume", the entry detail's). Cooled down like every tap on
    /// the topic's controls. Nil when ignored or nothing was enqueued (the run isn't stopped, or
    /// the topic has another open run: A15).
    ///
    /// `gap` (run-epic.md §1.6): `.active` is Carry on, where the time since the stop is active
    /// time of the lap and no pause. Skeleton: accepted and not sent yet, so every reopen is
    /// today's resume (the gap is a pause) until stream 2 (ports) carries it to the wire.
    @discardableResult
    public func reopen(runId: String, topicId: UUID, gap: RunReopenGap? = nil) async -> OutboxEnqueueResult? {
        guard !coolingDown(topicId.wireString), let writer = writer() else { return nil }
        return await guarded(topicId.wireString) { try await writer.tap(.reopen, runId, .current) } ?? nil
    }

    /// Removes a pause, a lap boundary or a reopened stop (`target`, an event id) of the run, or
    /// of its entry's timing (the entry detail's Remove, content-display.md §3.2). Cooled down.
    @discardableResult
    public func remove(runId: String, topicId: UUID, target: String) async -> OutboxEnqueueResult? {
        guard !coolingDown(topicId.wireString), let writer = writer() else { return nil }
        return await guarded(topicId.wireString) { try await writer.tap(.remove, runId, .event(target)) } ?? nil
    }

    /// Revert: the discard of a reopened run (active-surfaces.md §1.2 row 10), which undoes the
    /// reopen and keeps the entry (OQ-2). Cooled down: it sits where Discard was. True when it was
    /// enqueued.
    @discardableResult
    public func revert(run: LocalRun) async -> Bool {
        guard !coolingDown(run.topicId.wireString), let writer = writer() else { return false }
        let result = await guarded(run.topicId.wireString) { try await writer.tap(.discard, run.id, .current) } ?? nil
        return result != nil
    }

    /// The run's controls (active-surfaces.md §1.2): `RunPresentation.actions` with the two rows it
    /// can't express. Row 11: a "resuming" run (a reopen from its entry not yet acked) has none.
    /// Row 14: while a tap on the topic is being written, every one is disabled.
    public func actions(for run: LocalRun, timer: TopicTimer?, now: Date) -> [RunAction] {
        if run.resuming { return [] }
        let actions = RunPresentation.actions(run.state, status: run.status, timer: timer, now: now)
        guard isBusy(run.topicId) else { return actions }
        return actions.map { action in
            var action = action
            action.enabled = false
            return action
        }
    }

    /// Discard, after the confirmation. True when it was enqueued (or dropped the never-sent run,
    /// K6). Not cooled down: it follows a confirmation, never a double tap.
    @discardableResult
    public func discard(run: LocalRun) async -> Bool {
        guard let writer = writer() else { return false }
        let result = await guarded(run.topicId.wireString) { try await writer.tap(.discard, run.id, .current) } ?? nil
        return result != nil
    }

    // MARK: - The run epic's writes (docs/specs/run-epic.md §4.2): the skeleton's signatures

    /// Lap, naming the type the lap opens (run-epic.md §1.2); nil rotates as today. Cooled down
    /// like `tap`. Skeleton: `lapType` isn't sent yet (the lap rotates); stream 2 (ports).
    @discardableResult
    public func lap(run: LocalRun, lapType: String?, expect: RunTapExpect) async -> OutboxEnqueueResult? {
        await tap(.lap, run: run, expect: expect)
    }

    /// A time marker at `at` (server clock; nil: now) with an optional label (run-epic.md §1.3).
    /// Skeleton: nothing is written, nil; stream 2 (ports).
    @discardableResult
    public func mark(run: LocalRun, at: Int? = nil, label: String? = nil) async -> OutboxEnqueueResult? {
        nil  // stream 2 (ports): the `mark` event
    }

    /// Flags the segment `target` opened (a lap or next event's id, or the run id for the first
    /// segment) as bad data, or clears the flag (run-epic.md §1.4). Skeleton: nothing is written,
    /// nil; stream 2 (ports).
    @discardableResult
    public func exclude(runId: String, topicId: UUID, target: String, excluded: Bool) async -> OutboxEnqueueResult? {
        nil  // stream 2 (ports): the `exclude` event
    }

    /// The hold pad's writes (run-epic.md §2.9, R7): `events` one after the other, each against the
    /// local view as the one before left it, with no cooldown, and starting none for the buttons.
    /// It stops at the first event that wasn't written and reports it.
    ///
    /// Skeleton: a `.lap` is today's untyped Lap (its `lapType` and `at` aren't sent), a `.remove`
    /// today's remove, and a `.start` isn't written (the writer needs the topic's version);
    /// the per-run chain and the stamps are stream 2's (ports).
    public func pad(_ events: [PadEvent], topic: TopicRef, run: LocalRun?) async -> PadWriteResult {
        guard let writer = writer() else { return PadWriteResult(written: 0, failed: events.first) }
        var written = 0
        for event in events {
            var result: OutboxEnqueueResult?
            switch event {
            case .start:
                result = nil  // stream 2 (ports)
            case .lap:
                if let run { result = await guarded(topic.id) { try await writer.tap(.lap, run.id, .current) } ?? nil }
            case .remove(let target, _):
                if let run {
                    result = await guarded(topic.id) { try await writer.tap(.remove, run.id, .event(target)) } ?? nil
                }
            }
            guard result != nil else { return PadWriteResult(written: written, failed: event) }
            written += 1
        }
        return PadWriteResult(written: written, failed: nil)
    }

    /// The first, synchronous half of a tap (run-epic.md §3.2): the guards, a fresh id, the
    /// stamped `at` and the folded state, before anything is awaited. Nil when the tap is ignored.
    /// Skeleton: always nil (callers fall back to `tap`); stream 2 (ports) builds it.
    public func prepare(_ type: RunTapType, run: LocalRun, lapType: String? = nil) -> PreparedTap? {
        nil  // stream 2 (ports)
    }

    /// The second half: the write, with the prepared id and `at`. Skeleton: today's tap against
    /// the local view (the prepared id and `at` aren't used yet); stream 2 (ports).
    @discardableResult
    public func commit(_ prepared: PreparedTap) async -> OutboxEnqueueResult? {
        guard let writer = writer() else { return nil }
        return await guarded(prepared.topicId) { try await writer.tap(prepared.type, prepared.runId, .current) } ?? nil
    }

    private func guarded<T: Sendable>(_ topicId: String, _ body: () async throws -> T) async -> T? {
        let topicId = topicId.lowercased()
        busyTopics.insert(topicId)
        defer { busyTopics.remove(topicId) }
        do {
            let value = try await body()
            lastFailure = nil
            return value
        } catch {
            lastFailure = String(describing: error)
            return nil
        }
    }
}

extension RunActions.Writer {
    /// The session's `startRun` and `tapRun`: the façade, then a flush.
    @MainActor public init(session: AppSession) {
        self.init(
            start: { topic, version in try await session.startRun(topic: topic, version: version) },
            tap: { type, runId, target in try await session.tapRun(type, runId: runId, target: target) },
            backdate: { kind, runId, at in try await session.backdateRun(kind, runId: runId, at: at) },
            move: { runId, target, to in try await session.moveRun(runId: runId, target: target, to: to) })
    }
}

/// One write of the hold pad (run-epic.md §2.9).
public enum PadEvent: Sendable, Hashable {
    /// The press on an idle topic.
    case start
    case lap(lapType: String, at: Int)
    /// The re-press inside the grace window, the Undo chip.
    case remove(target: String, at: Int)
}

/// What `RunActions.pad` wrote: how many events, in order, and the first that wasn't (nil: all).
public struct PadWriteResult: Sendable, Hashable {
    public var written: Int
    public var failed: PadEvent?

    public init(written: Int, failed: PadEvent?) {
        self.written = written
        self.failed = failed
    }
}

/// A tap built on touch-down (run-epic.md §3.2): its event id and stamp are fixed here, and
/// `state` is the run's local state with the tap folded in. `RunActions.commit` writes it.
public struct PreparedTap: Sendable, Hashable {
    public var id: String
    public var type: RunTapType
    public var runId: String
    /// Lowercase.
    public var topicId: String
    /// Server clock, epoch ms.
    public var at: Int
    public var lapType: String?
    public var state: RunState

    public init(
        id: String, type: RunTapType, runId: String, topicId: String, at: Int, lapType: String? = nil, state: RunState
    ) {
        self.id = id
        self.type = type
        self.runId = runId
        self.topicId = topicId
        self.at = at
        self.lapType = lapType
        self.state = state
    }
}
