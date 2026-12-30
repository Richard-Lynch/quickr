import Foundation
import QuickrCore

/// The gates for the online-only writes while the server is behind this build (run-epic.md §1.9:
/// the app ships before the server). Queued writes wait in the outbox (`OutboxItem.needsLevel`);
/// publishing a topic version and Edit times never go through it, so their controls are disabled
/// instead, with `waitingText`.
public enum ServerLevelGate {
    /// The line under a disabled control, and the sync status while items wait.
    public static let waitingText = "Waiting for the server update"

    /// The level the run epic's shapes need.
    public static let runEpicLevel = 4

    /// Whether a server reporting `serverLevel` takes level-`level` shapes; true while its level
    /// isn't known yet (before its first answer), as `SyncStatus.serverSupports(level:)`.
    public static func supports(_ serverLevel: Int?, level: Int) -> Bool { serverLevel.map { $0 >= level } ?? true }

    /// The builder's three new timer fields (`auto_end_ms`, `run_noun`, a lap type's `target_ms`,
    /// §2.7): enabled once the server reports level 4.
    public static func builderFieldsEnabled(_ status: SyncStatus) -> Bool {
        status.serverSupports(level: runEpicLevel)
    }

    /// Edit times on `timing`: disabled while the server is behind when the run has a named lap, a
    /// flag or a mark, because the save would need `TimingEditSegment.lap_type` or `.excluded`
    /// (the older server refuses them) or would drop the marks. Any other run stays editable; its
    /// save sends no new field.
    public static func editTimesEnabled(_ timing: Timing, timer: TopicTimer?, status: SyncStatus) -> Bool {
        status.serverSupports(level: runEpicLevel) || !needsRunEpicLevel(timing, timer: timer)
    }

    /// "Save times" on `edit` (review F3 of https://github.com/Richard-Lynch/quickr/pull/474):
    /// disabled while the server is behind when the edit as it stands needs a level-4 field
    /// (`TimingDraft.Edit.needsLevel4`). `editTimesEnabled` reads the loaded timing; an edit can
    /// come to need one (a removed lap leaves the later ones out of rotation), and
    /// `TopicWrites.updateEntryTiming` refuses such a save whatever the form does.
    public static func saveTimesEnabled(_ edit: TimingDraft.Edit, timer: TopicTimer?, status: SyncStatus) -> Bool {
        status.serverSupports(level: runEpicLevel) || !edit.needsLevel4(laps: timer?.laps ?? [])
    }

    /// Whether an edit of `timing` needs the level-4 fields: a lap whose type isn't the one plain
    /// rotation gives it (it was named; a timing doesn't say so directly), an excluded segment, or
    /// a mark. `timer` is the run's version's; nil (unknown) reads any typed lap as named.
    public static func needsRunEpicLevel(_ timing: Timing, timer: TopicTimer?) -> Bool {
        if !timing.marks.isEmpty || timing.segments.contains(where: \.excluded) { return true }
        var walk = RunFold.LapWalk(timer?.laps ?? [])
        for segment in timing.segments where segment.kind == .lap {
            if walk.take().lapType != segment.lapType { return true }
        }
        return false
    }
}
