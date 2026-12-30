import Foundation
import Synchronization
import os

/// How long a run tap takes to show (run-epic.md §3.1, M2-1,
/// https://github.com/Richard-Lynch/quickr/issues/444): intervals from the touch to the local
/// write, the view's new state, the first frame with it, the Live Activity's update, the widgets'
/// reload and the server's answer; and from a Live Activity or widget intent's start to the same.
///
/// Compiled into every build. Each mark is one lock and a clock read; the signposts
/// (`OSSignposter`, subsystem `quickr`, category `run.latency`) cost nothing unless a tool records
/// them. The last 200 samples of each interval and surface are kept in memory, for the "Run
/// latency" screen (Settings) and `PerfRunTapUITests`.
///
/// **Which tap a mark belongs to.** A touch opens a pending tap; a mark closes that stage for
/// every pending tap that hasn't had it (one observation, one activity update or one widget
/// reload shows every write before it). A frame counts only after the state it draws. A pending
/// tap is dropped after `maxAge`, so a stage that never comes (no activity, no widget change) is
/// simply not sampled.
public final class RunLatency: Sendable {
    public static let shared = RunLatency()

    public enum Interval: String, Sendable, CaseIterable {
        /// Touch-down to the local write's commit.
        case tapWrite = "tap.write"
        /// Touch-down to the run's observation delivering on the main actor.
        case tapState = "tap.state"
        /// Touch-down to the display's next tick after the view saw the new state.
        case tapFrame = "tap.frame"
        /// Touch-down to `Activity.update` returning.
        case tapActivity = "tap.activity"
        /// Touch-down to the widgets' reload being requested.
        case tapWidget = "tap.widget"
        /// Touch-down to the server's answer being in the local view.
        case tapAck = "tap.ack"
        /// An intent's `perform()` starting to its local write's commit.
        case intentWrite = "intent.write"
        /// An intent's `perform()` starting to `Activity.update` returning.
        case intentActivity = "intent.activity"
        /// An intent's `perform()` starting to it returning (the flush included).
        case intentReturn = "intent.return"
        /// Not an interval: how far a shown clock's base moved when an ack or a pull landed.
        case correction

        /// The p95 budget in milliseconds (run-epic.md §3.1); nil where the spec sets none.
        /// `intent.activity` is the app's own share (100 ms of the 400 ms a Lock Screen tap gets).
        public var budgetMs: Double? {
            switch self {
            case .tapFrame: 33
            case .tapActivity, .tapWidget: 150
            case .intentActivity, .correction: 100
            case .tapWrite, .tapState, .tapAck, .intentWrite, .intentReturn: nil
            }
        }
    }

    /// A tap's stages, in the order they normally come.
    public enum Stage: Sendable, CaseIterable {
        case write, state, frame, activity, widget, ack

        var interval: Interval {
            switch self {
            case .write: .tapWrite
            case .state: .tapState
            case .frame: .tapFrame
            case .activity: .tapActivity
            case .widget: .tapWidget
            case .ack: .tapAck
            }
        }
    }

    /// An intent's stages.
    public enum IntentStage: Sendable, CaseIterable {
        case write, activity, returned

        var interval: Interval {
            switch self {
            case .write: .intentWrite
            case .activity: .intentActivity
            case .returned: .intentReturn
            }
        }
    }

    /// One line of the summary: an interval on a surface.
    public struct Row: Sendable, Hashable, Identifiable {
        public var interval: Interval
        public var surface: String
        public var count: Int
        public var medianMs: Double
        public var p95Ms: Double
        public var worstMs: Double

        public var id: String { "\(interval.rawValue)/\(surface)" }
        /// Whether p95 is within the interval's budget; nil without one.
        public var withinBudget: Bool? { interval.budgetMs.map { p95Ms <= $0 } }
    }

    /// Samples kept per interval and surface.
    public static let capacity = 200
    /// Notes kept.
    public static let noteCapacity = 100
    /// Pending taps (or intents) kept.
    static let pendingCapacity = 8

    private struct Key: Hashable {
        var interval: Interval
        var surface: String
    }

    private struct Pending {
        var surface: String
        var at: Duration
        var done: Set<Interval> = []
        var signposts: [Interval: OSSignpostIntervalState] = [:]
    }

    private struct State {
        var taps: [Pending] = []
        var intents: [Pending] = []
        var samples: [Key: [Double]] = [:]
        var notes: [String] = []
    }

    private let state = Mutex(State())
    private let now: @Sendable () -> Duration
    private let maxAge: Duration
    private let signposter = OSSignposter(subsystem: "quickr", category: "run.latency")

    /// Where the default clock counts from.
    public static let origin = ContinuousClock.now

    /// - Parameters:
    ///   - now: a monotonic clock (tests pass their own).
    ///   - maxAge: how long a touch waits for its stages.
    public init(
        now: @escaping @Sendable () -> Duration = { ContinuousClock.now - RunLatency.origin },
        maxAge: Duration = .seconds(60)
    ) {
        self.now = now
        self.maxAge = maxAge
    }

    // MARK: - Taps

    /// A finger came down on a run control of `surface` ("run.button", "run.pad", "home.card").
    public func touchDown(_ surface: String) {
        let at = now()
        state.withLock { state in
            var pending = Pending(surface: surface, at: at)
            for stage in [Stage.write, .state, .frame, .activity] {
                pending.signposts[stage.interval] = signposter.beginInterval(stage.interval.signpostName)
            }
            Self.push(pending, to: &state.taps)
        }
    }

    /// `stage` happened: sampled for every pending tap still waiting for it.
    public func mark(_ stage: Stage) {
        let at = now()
        state.withLock { state in
            close(stage.interval, in: &state.taps, at: at, samples: &state.samples) { pending in
                stage != .frame || pending.done.contains(.tapState)
            }
        }
    }

    // MARK: - Intents

    /// A Live Activity button's, widget's, Control's or Siri's intent started (`surface`:
    /// "activity", "intent").
    public func intentBegan(_ surface: String) {
        let at = now()
        state.withLock { state in
            var pending = Pending(surface: surface, at: at)
            for stage in IntentStage.allCases {
                pending.signposts[stage.interval] = signposter.beginInterval(stage.interval.signpostName)
            }
            Self.push(pending, to: &state.intents)
        }
    }

    public func intentMark(_ stage: IntentStage) {
        let at = now()
        state.withLock { state in
            close(stage.interval, in: &state.intents, at: at, samples: &state.samples) { _ in true }
        }
    }

    /// `Activity.update` returned: `tap.activity` for the pending taps, `intent.activity` for the
    /// pending intents.
    public func activityUpdated() {
        mark(.activity)
        intentMark(.activity)
    }

    // MARK: - Events

    /// A shown clock's base moved by `ms` when an ack or a pull landed (either way: the size).
    public func correction(ms: Int, surface: String) {
        signposter.emitEvent("correction", "\(ms) ms \(surface, privacy: .public)")
        state.withLock { state in
            Self.add(Double(abs(ms)), to: Key(interval: .correction, surface: surface), in: &state.samples)
        }
    }

    /// A line for the export (what an update carried, how a flush ended), stamped with the wall
    /// clock. No secrets, no topic names: ids, revisions, counts and durations only.
    public func note(_ text: String) {
        let stamp = Date().formatted(.iso8601.time(includingFractionalSeconds: true))
        state.withLock { state in
            state.notes.append("\(stamp) \(text)")
            if state.notes.count > Self.noteCapacity { state.notes.removeFirst(state.notes.count - Self.noteCapacity) }
        }
    }

    // MARK: - Reading

    /// Every interval and surface with a sample, in interval order then by surface.
    public func rows() -> [Row] {
        let samples = state.withLock { $0.samples }
        let order = Interval.allCases
        return samples.compactMap { key, values -> Row? in
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            return Row(
                interval: key.interval, surface: key.surface, count: sorted.count, medianMs: Self.median(sorted),
                p95Ms: Self.percentile(sorted, 0.95), worstMs: sorted[sorted.count - 1])
        }
        .sorted { a, b in
            let (ia, ib) = (order.firstIndex(of: a.interval) ?? 0, order.firstIndex(of: b.interval) ?? 0)
            return ia != ib ? ia < ib : a.surface < b.surface
        }
    }

    public func notes() -> [String] { state.withLock { $0.notes } }

    /// The summary as text, one line per row, then `extra` and the notes: what the screen copies
    /// and the UI test reads.
    public func report(extra: [String] = [], notes withNotes: Bool = true) -> String {
        var lines = rows().map { row in
            let budget = row.interval.budgetMs.map { " budget=\(Self.format($0))" } ?? ""
            return "\(row.interval.rawValue) \(row.surface) n=\(row.count) median=\(Self.format(row.medianMs))"
                + " p95=\(Self.format(row.p95Ms)) worst=\(Self.format(row.worstMs))\(budget)"
        }
        if lines.isEmpty { lines = ["no samples"] }
        return (lines + extra + (withNotes ? notes() : [])).joined(separator: "\n")
    }

    public func reset() {
        state.withLock { $0 = State() }
    }

    /// The milliseconds since `began`, for a note: "12.3".
    public static func ms(since began: ContinuousClock.Instant) -> String {
        let elapsed = ContinuousClock.now - began
        return format(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
    }

    /// One decimal, no grouping: "12.3".
    public static func format(_ ms: Double) -> String { String(format: "%.1f", ms) }

    /// The middle of `sorted` (the mean of the two middle ones when even).
    static func median(_ sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// Nearest rank: the smallest sample with at least `p` of them at or below it.
    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let rank = Int((p * Double(sorted.count)).rounded(.up))
        return sorted[min(sorted.count, max(1, rank)) - 1]
    }

    // MARK: - Private

    private static func push(_ pending: Pending, to list: inout [Pending]) {
        list.append(pending)
        if list.count > pendingCapacity { list.removeFirst(list.count - pendingCapacity) }
    }

    private static func add(_ ms: Double, to key: Key, in samples: inout [Key: [Double]]) {
        samples[key, default: []].append(ms)
        if let count = samples[key]?.count, count > capacity { samples[key]?.removeFirst(count - capacity) }
    }

    /// Samples `interval` for every pending entry younger than `maxAge` that hasn't had it and
    /// that `ready` admits; drops the entries that are too old.
    private func close(
        _ interval: Interval, in list: inout [Pending], at: Duration, samples: inout [Key: [Double]],
        ready: (Pending) -> Bool
    ) {
        list.removeAll { at - $0.at > maxAge }
        for index in list.indices where !list[index].done.contains(interval) && ready(list[index]) {
            list[index].done.insert(interval)
            let elapsed = at - list[index].at
            let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
            Self.add(ms, to: Key(interval: interval, surface: list[index].surface), in: &samples)
            if let signpost = list[index].signposts.removeValue(forKey: interval) {
                signposter.endInterval(interval.signpostName, signpost)
            }
        }
    }
}

extension RunLatency.Interval {
    /// A signpost's name must be a literal.
    fileprivate var signpostName: StaticString {
        switch self {
        case .tapWrite: "tap.write"
        case .tapState: "tap.state"
        case .tapFrame: "tap.frame"
        case .tapActivity: "tap.activity"
        case .tapWidget: "tap.widget"
        case .tapAck: "tap.ack"
        case .intentWrite: "intent.write"
        case .intentActivity: "intent.activity"
        case .intentReturn: "intent.return"
        case .correction: "correction"
        }
    }
}

/// What a run observation tells `RunLatency` (run-epic.md §3.1): `tap.ack` when a run has fewer
/// queued events than at the delivery before (the server's answer was applied), and a
/// `correction` when the open segment of a run starts at another instant than it did (the ack or
/// a pull moved the base of the clock on screen; a Move by the user counts too).
public struct RunLatencyWatch {
    private struct Seen {
        var queued: Int
        var segment: Int?
        var segmentStartedAt: Int?
    }

    private var seen: [String: Seen] = [:]
    private let latency: RunLatency

    public init(_ latency: RunLatency = .shared) {
        self.latency = latency
    }

    public mutating func observe(_ runs: [LocalRun]) {
        var acked = false
        var next: [String: Seen] = [:]
        for run in runs {
            let open = run.state.open
            let now = Seen(queued: run.queued.count, segment: open?.index, segmentStartedAt: open?.startedAt)
            if let before = seen[run.id] {
                if now.queued < before.queued { acked = true }
                if let was = before.segmentStartedAt, let at = now.segmentStartedAt, before.segment == now.segment,
                    was != at
                {
                    latency.correction(ms: at - was, surface: "segment")
                }
            }
            next[run.id] = now
        }
        seen = next
        if acked { latency.mark(.ack) }
    }
}
