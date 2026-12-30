/// The run's active time so far per lap type, live: the closed laps of each type plus the open
/// one ("Inhale 1:12 of 2:00"). For the run screen's totals row and the home card's line.
public struct RunLapSum: Sendable, Hashable, Identifiable {
    /// The lap type's key.
    public var key: String
    public var label: String
    /// Active time in laps of this type, the open lap included.
    public var ms: Int
    /// How many laps of this type, the open one included.
    public var laps: Int
    /// The open lap is of this type.
    public var isCurrent: Bool

    public var id: String { key }

    public init(key: String, label: String, ms: Int, laps: Int, isCurrent: Bool) {
        self.key = key
        self.label = label
        self.ms = ms
        self.laps = laps
        self.isCurrent = isCurrent
    }
}

extension RunPresentation {
    /// One sum per lap type of `timer`, in its order, zero for a type with no lap yet; then any
    /// type the run has that the timer doesn't (an older version's), by first appearance, under
    /// its key. Empty when the timer has no lap types and the run no typed lap. Untyped laps and
    /// steps aren't counted, and neither is a lap flagged bad data (`excluded`, run-epic.md §1.4:
    /// out of the sums and the target; its type still gets a row). `now` is on the run clock, as
    /// for `segmentMs`.
    public static func lapSums(_ state: RunState, timer: TopicTimer?, now: Int) -> [RunLapSum] {
        var sums = (timer?.laps ?? []).map {
            RunLapSum(key: $0.key, label: $0.label, ms: 0, laps: 0, isCurrent: false)
        }
        func add(_ key: String, ms: Int, current: Bool) {
            let index: Int
            if let found = sums.firstIndex(where: { $0.key == key }) {
                index = found
            } else {
                sums.append(RunLapSum(key: key, label: key, ms: 0, laps: 0, isCurrent: false))
                index = sums.count - 1
            }
            sums[index].ms += ms
            sums[index].laps += 1
            if current { sums[index].isCurrent = true }
        }
        for segment in state.segments where segment.kind == .lap && !segment.excluded {
            if let key = segment.lapType, !key.isEmpty { add(key, ms: segment.activeMs, current: false) }
        }
        if let open = state.open, open.kind == .lap, let key = open.lapType, !key.isEmpty {
            if open.excluded {
                // Left out of the sum, but still the current type.
                if let index = sums.firstIndex(where: { $0.key == key }) { sums[index].isCurrent = true }
            } else {
                add(key, ms: segmentMs(state, now: now), current: true)
            }
        }
        return sums
    }

    /// How many Lap taps take a run whose open lap is of type `from` to one of type `to`, the
    /// types rotating in `timer`'s order (timers2.md §1.1): 0 when it is there already, nil when
    /// either isn't one of the timer's types. A lap can't name its type, so reaching a later type
    /// passes through the ones between, each a lap of no length.
    public static func lapsToReach(_ to: String, from: String?, timer: TopicTimer?) -> Int? {
        guard let types = timer?.laps.map(\.key), let target = types.firstIndex(of: to), let from,
            let current = types.firstIndex(of: from)
        else { return nil }
        return (target - current + types.count) % types.count
    }
}
