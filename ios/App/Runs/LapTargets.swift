import Foundation
import Observation
import QuickrCore

/// A target of total time per lap type and run ("Inhale: 2:00 a bowl"), kept on this iPhone in the
/// app's defaults, by topic and lap type key. Not synced: a prototype of targets, until the timer
/// itself can carry them.
@MainActor @Observable
final class LapTargets {
    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped on every change, so views that read a target re-read it.
    private var revision = 0

    init(defaults: UserDefaults) { self.defaults = defaults }

    static func key(topicId: UUID, lapType: String) -> String {
        "lapTarget.\(topicId.uuidString.lowercased()).\(lapType)"
    }

    /// The target in milliseconds; nil when none is set.
    func ms(topicId: UUID, lapType: String) -> Int? {
        _ = revision
        let value = defaults.integer(forKey: Self.key(topicId: topicId, lapType: lapType))
        return value > 0 ? value : nil
    }

    /// Sets the target, or clears it with nil or a value that isn't positive.
    func set(_ ms: Int?, topicId: UUID, lapType: String) {
        let key = Self.key(topicId: topicId, lapType: lapType)
        if let ms, ms > 0 { defaults.set(ms, forKey: key) } else { defaults.removeObject(forKey: key) }
        revision += 1
    }
}
