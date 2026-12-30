import Foundation

/// The hold pad's gesture, as a pure state machine (run-epic.md §2.9): touch samples in, stages
/// and events out. The view feeds it the finger's position and the server clock; it says which
/// stage the pad shows and which run events to write. It holds no run and writes nothing.
///
/// - **Press** opens the first lap type; **each slide past the ring, in any direction** opens the
///   next one in order, up to the one before the last; **the lift** opens the last, by name.
/// - **The ring** is centred on the press, and re-centres on the finger at every swap. How far the
///   finger must go depends on its speed: `slowRadius` for a drift, down to `fastRadius` for a
///   flick.
/// - **The grace window.** The lift's lap is written at the lift instant. A press within
///   `graceMs` removes it again and resumes the stage the finger left; later, a press starts a
///   new cycle.
/// - **A wrong slide** can be undone for `undoMs`: a remove of the lap the slide opened.
public struct HoldPadModel: Sendable, Hashable {
    /// A point, in any one coordinate space (the app uses the screen's).
    public struct Point: Sendable, Hashable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        public func distance(to other: Point) -> Double { hypot(x - other.x, y - other.y) }
    }

    /// One write the gesture asks for. A lap carries a `token`, so a later remove can name it
    /// before its event id is known.
    public enum Event: Sendable, Hashable {
        /// The press on an idle topic: the start opens the first lap type.
        case start
        case lap(lapType: String, at: Int, token: Int)
        /// A remove of the lap written with `token`: the re-press inside the window, the Undo chip.
        case remove(token: Int, at: Int)
    }

    public enum Phase: Sendable, Hashable {
        /// No finger and no window: the full circle.
        case rest
        /// A finger is down, at the stage `stage` (an index into `types`).
        case pressed(stage: Int)
        /// The finger left `stage` at `liftedAt`; `token` is the lift's lap, removed on a re-press.
        case grace(stage: Int, liftedAt: Int, token: Int)
    }

    /// The slide that can still be undone: the stage it opened, its lap, and until when.
    public struct Undo: Sendable, Hashable {
        public var stage: Int
        public var token: Int
        public var until: Int

        public init(stage: Int, token: Int, until: Int) {
            self.stage = stage
            self.token = token
            self.until = until
        }
    }

    /// A drift at `slowSpeed` or under needs `slowRadius`; a flick at `fastSpeed` or over needs
    /// `fastRadius`; linear between (points, points per second).
    public static let slowRadius = 64.0
    public static let fastRadius = 28.0
    public static let slowSpeed = 120.0
    public static let fastSpeed = 600.0
    public static let graceMs = 5000
    public static let undoMs = 5000
    /// The stretch of samples the speed is measured over.
    static let speedWindowMs = 100

    /// The lap types' keys, in the timer's order.
    public let types: [String]
    public private(set) var phase: Phase = .rest
    /// The ring's centre while a finger is down.
    public private(set) var centre: Point?
    public private(set) var undo: Undo?
    /// Counts the stages opened by a press or a slide, and the lifts: a haptic for each.
    public private(set) var stageCount = 0
    public private(set) var liftCount = 0
    private var nextToken = 0
    private var samples: [Sample] = []

    private struct Sample: Sendable, Hashable {
        var point: Point
        var time: Int
    }

    public init(types: [String]) {
        self.types = types
    }

    /// Whether a topic with these lap types gets the pad at all: two or more.
    public var usable: Bool { types.count >= 2 }
    /// The last stage a slide can open: the one before the last type.
    private var lastSlideStage: Int { types.count - 2 }

    /// The stage the pad shows: under the finger, or the one a re-press would resume.
    public var stage: Int? {
        switch phase {
        case .rest: nil
        case .pressed(let stage): stage
        case .grace(let stage, _, _): stage
        }
    }

    public var isPressed: Bool {
        if case .pressed = phase { true } else { false }
    }

    /// The type the next gesture opens from here: the next slide's, or the lift's.
    public var nextType: String? {
        guard case .pressed(let stage) = phase else { return nil }
        return stage < lastSlideStage ? types[stage + 1] : types.last
    }

    /// The lift's lap while its window is open.
    public var graceToken: Int? {
        if case .grace(_, _, let token) = phase { token } else { nil }
    }

    /// How much of the grace window is left at `time`, in ms; nil outside one.
    public func graceLeft(at time: Int) -> Int? {
        guard case .grace(_, let liftedAt, _) = phase else { return nil }
        return max(0, Self.graceMs - (time - liftedAt))
    }

    /// The next instant something expires by itself (the window, the Undo chip).
    public var deadline: Int? {
        var times: [Int] = []
        if case .grace(_, let liftedAt, _) = phase { times.append(liftedAt + Self.graceMs) }
        if let undo { times.append(undo.until) }
        return times.min()
    }

    /// The finger's distance from the ring's centre as a share of the drawn ring, 0 to 1 (the
    /// rhythm prototype's "intensity", §2.10). It reads only movement inside the ring.
    public var intensity: Double {
        guard let centre, let last = samples.last else { return 0 }
        return min(1, last.point.distance(to: centre) / Self.slowRadius)
    }

    /// How far the finger must be from the centre to swap, at `speed` points per second.
    public static func threshold(speed: Double) -> Double {
        let share = min(1, max(0, (speed - slowSpeed) / (fastSpeed - slowSpeed)))
        return slowRadius - share * (slowRadius - fastRadius)
    }

    // MARK: - Touches

    /// A finger came down at `point`. `open` is the type of the run's open lap; nil when the topic
    /// has no open run (the press starts one).
    public mutating func press(at point: Point, time: Int, open: String?) -> [Event] {
        guard usable, !isPressed else { return [] }
        tick(time)
        var events: [Event] = []
        if case .grace(let stage, _, let token) = phase {
            // Inside the window: the lift's lap goes, and the stage carries on unbroken.
            events.append(.remove(token: token, at: time))
            phase = .pressed(stage: stage)
        } else {
            if open == nil {
                events.append(.start)
            } else if open != types[0] {
                events.append(lap(types[0], at: time))
            }
            phase = .pressed(stage: 0)
            undo = nil
        }
        stageCount += 1
        centre = point
        samples = [Sample(point: point, time: time)]
        return events
    }

    /// The finger moved to `point`.
    public mutating func move(to point: Point, time: Int) -> [Event] {
        guard case .pressed(let stage) = phase, let centre else { return [] }
        tick(time)
        samples.append(Sample(point: point, time: time))
        samples = samples.filter { time - $0.time <= Self.speedWindowMs }
        guard stage < lastSlideStage, point.distance(to: centre) >= Self.threshold(speed: speed) else { return [] }
        let event = lap(types[stage + 1], at: time)
        phase = .pressed(stage: stage + 1)
        self.centre = point
        stageCount += 1
        undo = Undo(stage: stage + 1, token: nextToken - 1, until: time + Self.undoMs)
        return [event]
    }

    /// The finger left the pad: the last type, written now, and the window opens.
    public mutating func lift(time: Int) -> [Event] {
        guard case .pressed(let stage) = phase, let last = types.last else { return [] }
        tick(time)
        let event = lap(last, at: time)
        phase = .grace(stage: stage, liftedAt: time, token: nextToken - 1)
        centre = nil
        samples = []
        liftCount += 1
        return [event]
    }

    /// The system took the touch away (a call, an alert): a lift.
    public mutating func cancel(time: Int) -> [Event] { lift(time: time) }

    // MARK: - The window and the chip

    /// Time passed: the window and the Undo chip end at their time.
    public mutating func tick(_ time: Int) {
        if case .grace(_, let liftedAt, _) = phase, time - liftedAt >= Self.graceMs { phase = .rest }
        if let undo, time >= undo.until { self.undo = nil }
    }

    /// The window ends early: the app left the foreground, the run paused or stopped, or another
    /// device wrote to it. The lift's lap stands.
    public mutating func endWindow() {
        if case .grace = phase { phase = .rest }
        undo = nil
    }

    /// "New Inhale" inside the window: it ends the window and opens the first type.
    public mutating func newCycle(time: Int) -> [Event] {
        guard case .grace = phase else { return [] }
        phase = .rest
        undo = nil
        return [lap(types[0], at: time)]
    }

    /// The Undo chip: a remove of the lap the last slide opened, so the stage before carries on.
    public mutating func undoSlide(time: Int) -> [Event] {
        tick(time)
        guard let undo else { return [] }
        self.undo = nil
        switch phase {
        case .pressed(let stage) where stage == undo.stage:
            phase = .pressed(stage: stage - 1)
            if let last = samples.last { centre = last.point }
        case .grace(let stage, let liftedAt, let token) where stage == undo.stage:
            phase = .grace(stage: stage - 1, liftedAt: liftedAt, token: token)
        default: break
        }
        return [.remove(token: undo.token, at: time)]
    }

    /// A write failed: back to the full circle; the run says where it is.
    public mutating func reset() {
        phase = .rest
        centre = nil
        undo = nil
        samples = []
    }

    // MARK: - Private

    private mutating func lap(_ type: String, at time: Int) -> Event {
        defer { nextToken += 1 }
        return .lap(lapType: type, at: time, token: nextToken)
    }

    /// The finger's speed over the last `speedWindowMs`, in points per second.
    private var speed: Double {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return 0 }
        var path = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) { path += a.point.distance(to: b.point) }
        return path / (Double(last.time - first.time) / 1000)
    }
}
