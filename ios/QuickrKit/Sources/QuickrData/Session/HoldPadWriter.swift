import Foundation
import OSLog
import Observation
import QuickrCore

/// Writes what the hold pad's gesture asks for (`HoldPadModel.Event`, run-epic.md §2.9) through
/// `RunActions.pad`, in gesture order.
///
/// - **One press, one run.** `press(run:)` binds the gesture to the run the pad showed; on an idle
///   pad the `.start` binds it to the run it starts. Every later event of the gesture (the slides,
///   the lift, the re-press's remove, the Undo chip) goes to that run by id and to no other.
/// - **Tokens.** The model names a lap by a token before its event exists. After each lap is
///   written the run's open lap is read back and its event id kept (`ids`), so a remove can name it.
/// - **Failures are counted** (`failures`): an event that wasn't written (the run has paused or
///   stopped, the store couldn't be read, the outbox refused) stops the rest of its batch, and
///   everything after it until the next `press(run:)`. The pad shows "That wasn't saved".
@MainActor @Observable
public final class HoldPadWriter {
    /// The local view, as the writer reads it between writes.
    public struct Reader: Sendable {
        /// The local run an id routes to.
        public var run: @Sendable (String) async throws -> LocalRun?
        /// The topic's open run.
        public var open: @Sendable (TopicRef) async throws -> LocalRun?

        public init(
            run: @escaping @Sendable (String) async throws -> LocalRun?,
            open: @escaping @Sendable (TopicRef) async throws -> LocalRun?
        ) {
            self.run = run
            self.open = open
        }

        public init(store: LocalStore) {
            self.init(
                run: { id in
                    guard let id = UUID(uuidString: id) else { return nil }
                    return try await store.runs.localRun(id: id)
                },
                open: { topic in
                    guard let id = UUID(uuidString: topic.id) else { return nil }
                    return try await store.runs.openRun(topicId: id)
                })
        }
    }

    /// How many batches have failed.
    public private(set) var failures = 0
    /// The event ids of the laps written, by the model's token.
    public private(set) var ids: [Int: String] = [:]
    @ObservationIgnored private var chain: Task<Bool, Never>?
    @ObservationIgnored private var runId: String?
    /// A write of this gesture failed: nothing more is written until the next press.
    @ObservationIgnored private var broken = false

    public init() {}

    /// A new press (not a re-press inside the grace window): the gesture is bound to `run`, the
    /// one the pad shows, or to the run its `.start` makes when nil.
    public func press(run: String?) {
        enqueue { writer in
            writer.runId = run
            writer.broken = false
            return true
        }
    }

    /// Writes `events` after everything sent before. The task's value is whether all were written.
    @discardableResult
    public func send(
        _ events: [HoldPadModel.Event], topic: TopicRef, actions: RunActions, reader: Reader?
    ) -> Task<Bool, Never> {
        guard !events.isEmpty else { return Task { true } }
        return enqueue { writer in
            guard !writer.broken, let reader else {
                writer.fail()
                return false
            }
            for event in events {
                guard await writer.write(event, topic: topic, actions: actions, reader: reader) else {
                    writer.fail()
                    return false
                }
            }
            return true
        }
    }

    private func fail() {
        broken = true
        failures += 1
    }

    @discardableResult
    private func enqueue(_ step: @escaping @MainActor (HoldPadWriter) async -> Bool) -> Task<Bool, Never> {
        let previous = chain
        let task = Task { @MainActor [weak self] () -> Bool in
            _ = await previous?.value
            guard let self else { return false }
            return await step(self)
        }
        chain = task
        return task
    }

    private func write(_ event: HoldPadModel.Event, topic: TopicRef, actions: RunActions, reader: Reader) async -> Bool {
        do {
            switch event {
            case .start:
                // A run the pad hadn't drawn yet is open already: the gesture is bound to it.
                if let open = try await reader.open(topic) {
                    runId = open.id
                    return true
                }
                guard await actions.pad([.start], topic: topic, run: nil).failed == nil,
                    let started = try await reader.open(topic)
                else { return false }
                runId = started.id
                return true
            case .lap(let lapType, let at, let token):
                guard let run = try await running(reader), run.timer?.laps.contains(where: { $0.key == lapType }) == true
                else { return false }
                // The pad drew an older state: the type is open already, and no lap of no length is written.
                if let open = run.state.open, open.lapType == lapType {
                    if let id = open.eventId { ids[token] = id }
                    return true
                }
                guard await actions.pad([.lap(lapType: lapType, at: at)], topic: topic, run: run).failed == nil
                else { return false }
                // The lap just written is the open one: its id, for a remove that names the token.
                if let open = try await reader.run(run.id)?.state.open, open.lapType == lapType, let id = open.eventId {
                    ids[token] = id
                }
                return true
            case .remove(let token, let at):
                guard let target = ids[token], let run = try await running(reader) else { return false }
                return await actions.pad([.remove(target: target, at: at)], topic: topic, run: run).failed == nil
            }
        } catch {
            Self.log.error("hold pad: reading the run failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// The gesture's run, if it is still open and running.
    private func running(_ reader: Reader) async throws -> LocalRun? {
        guard let runId, let run = try await reader.run(runId), run.isOpen, run.status == .running, !run.resuming
        else { return nil }
        return run
    }

    private static let log = Logger(subsystem: "com.bahumia.quickr", category: "hold-pad")
}
