import Foundation

/// The Edit times steppers (the PWA's `nudgeRange` / `withNudge` in `timingEdit.ts`): each time
/// moves by −1 min … +1 min without typing, clamped so it never crosses its neighbours, by the
/// same rules ``TimingDraft/check(timer:now:)`` applies (T2: segment ends in order; T3: pauses in
/// order and inside the run; the 7-day limit; the `captured_at` bounds). Equal to a neighbour is
/// allowed, as the server allows it.
extension TimingDraft {
    /// A time the steppers move, by its index in the draft.
    public enum Boundary: Sendable, Hashable {
        case start
        case segmentEnd(Int)
        case pauseStart(Int)
        case pauseEnd(Int)

        /// Its form field path (`segments.1.ended_at`), as the checks and the server name it.
        public var path: String {
            switch self {
            case .start: "started_at"
            case .segmentEnd(let i): "segments.\(i).ended_at"
            case .pauseStart(let i): "pauses.\(i).start"
            case .pauseEnd(let i): "pauses.\(i).end"
            }
        }
    }

    /// The steppers under each time, in signed seconds.
    public static let nudgeSteps = [-60, -10, -1, 1, 10, 60]

    /// A boundary's field and its text; nil when the index is out of range.
    private func field(_ boundary: Boundary) -> (id: Field, text: String)? {
        switch boundary {
        case .start:
            return (.startedAt, startedAt)
        case .segmentEnd(let i):
            guard segments.indices.contains(i) else { return nil }
            return (.segmentEnd(segments[i].id), segments[i].endedAt)
        case .pauseStart(let i):
            guard pauses.indices.contains(i) else { return nil }
            return (.pauseStart(pauses[i].id), pauses[i].start)
        case .pauseEnd(let i):
            guard pauses.indices.contains(i) else { return nil }
            return (.pauseEnd(pauses[i].id), pauses[i].end)
        }
    }

    /// The instant a boundary shows now; nil when it doesn't parse.
    public func instant(of boundary: Boundary) -> Int? {
        field(boundary).flatMap { instant($0.id, $0.text) }
    }

    /// Where the steppers may move `boundary`: its instant now and the instants it can't cross. A
    /// neighbour that doesn't parse bounds nothing. Nil when the boundary itself doesn't parse, or
    /// nothing is left between its neighbours.
    public func nudgeRange(_ boundary: Boundary, now: Int) -> (value: Int, range: ClosedRange<Int>)? {
        guard let value = instant(of: boundary) else { return nil }
        var lows: [Int?] = [Self.minInstant]
        var highs: [Int?] = [now + Self.maxAheadMs]
        let last = segments.count - 1
        let n = pauses.count
        let start = instant(of: .start)
        let runEnd = last >= 0 ? instant(of: .segmentEnd(last)) : nil
        switch boundary {
        case .start:
            if last >= 0 { highs.append(instant(of: .segmentEnd(0))) }
            if n > 0 { highs.append(instant(of: .pauseStart(0))) }
            if let runEnd { lows.append(runEnd - RunFold.maxRunMs) }
        case .segmentEnd(let i):
            lows.append(i == 0 ? start : instant(of: .segmentEnd(i - 1)))
            if i < last {
                highs.append(instant(of: .segmentEnd(i + 1)))
            } else {
                // The run's end: after every pause, and within 7 days of the start.
                if n > 0 { lows.append(instant(of: .pauseEnd(n - 1))) }
                if let start { highs.append(start + RunFold.maxRunMs) }
            }
        case .pauseStart(let j):
            lows.append(j == 0 ? start : instant(of: .pauseEnd(j - 1)))
            highs.append(instant(of: .pauseEnd(j)))
        case .pauseEnd(let j):
            lows.append(instant(of: .pauseStart(j)))
            highs.append(j + 1 < n ? instant(of: .pauseStart(j + 1)) : runEnd)
        }
        let lo = lows.compactMap { $0 }.max() ?? Self.minInstant
        let hi = highs.compactMap { $0 }.min() ?? now + Self.maxAheadMs
        return lo <= hi ? (value, lo...hi) : nil
    }

    /// The instant a step of `seconds` leads to, clamped between the neighbours; nil when the
    /// boundary can't move that way (it is at its bound already, or can't move at all).
    public func nudgeTarget(_ boundary: Boundary, by seconds: Int, now: Int) -> Int? {
        guard let (value, range) = nudgeRange(boundary, now: now) else { return nil }
        let to = Swift.min(range.upperBound, Swift.max(range.lowerBound, value + seconds * 1000))
        return (seconds < 0 ? to < value : to > value) ? to : nil
    }

    /// Moves `boundary` by `seconds`, clamped so it never crosses a neighbour. The field remembers
    /// the exact instant it moved to (as an original), so a boundary clamped onto a neighbour's
    /// millisecond is equal to it, never a fraction of a second before it. False when it can't
    /// move that way.
    @discardableResult
    public mutating func nudge(_ boundary: Boundary, by seconds: Int, now: Int) -> Bool {
        guard let (id, _) = field(boundary), let to = nudgeTarget(boundary, by: seconds, now: now) else {
            return false
        }
        let text = clock.text(to)
        originals[id] = Original(text: text, ms: to)
        switch boundary {
        case .start: startedAt = text
        case .segmentEnd(let i): segments[i].endedAt = text
        case .pauseStart(let i): pauses[i].start = text
        case .pauseEnd(let i): pauses[i].end = text
        }
        return true
    }
}
