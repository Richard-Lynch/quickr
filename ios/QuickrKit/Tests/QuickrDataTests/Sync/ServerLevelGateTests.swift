import Foundation
import QuickrCore
import Testing

@testable import QuickrData

/// run-epic.md §1.9: the online-only writes are gated, not queued, while the server is behind.
@Suite struct ServerLevelGateTests {
    static let smoke = TopicTimer(
        steps: [],
        laps: ["inhale", "hold", "exhale", "rest"].map { TopicTimer.LapType(key: $0, label: $0.capitalized) })

    static func status(_ level: Int?) -> SyncStatus {
        var status = SyncStatus()
        status.serverApiLevel = level
        return status
    }

    static func timing(_ types: [String], excluded: Int? = nil, marks: [RunMark] = []) -> Timing {
        let segments = types.enumerated().map { i, type in
            RunSegment(
                kind: .lap, step: nil, label: type, startedAt: i * 1000, endedAt: (i + 1) * 1000, activeMs: 1000,
                pausedMs: 0, lapType: type, excluded: i == excluded)
        }
        return Timing(
            startedAt: 0, endedAt: types.count * 1000, activeMs: types.count * 1000, pausedMs: 0, complete: true,
            edited: false, segments: segments, skipped: [], pauses: [], marks: marks)
    }

    @Test func testBuilderFieldsDisabledWhileServerIsBehind() {
        #expect(!ServerLevelGate.builderFieldsEnabled(Self.status(3)))
        #expect(ServerLevelGate.builderFieldsEnabled(Self.status(4)))
        #expect(ServerLevelGate.builderFieldsEnabled(Self.status(nil)), "unknown until the first answer")
        #expect(ServerLevelGate.waitingText == "Waiting for the server update")
    }

    @Test func testEditTimesDisabledForTypedRunWhileServerIsBehind() {
        let rotated = Self.timing(["inhale", "hold", "exhale", "rest", "inhale"])
        let named = Self.timing(["inhale", "rest", "inhale"])
        let behind = Self.status(3)
        #expect(ServerLevelGate.editTimesEnabled(rotated, timer: Self.smoke, status: behind), "rotation needs no field")
        #expect(!ServerLevelGate.editTimesEnabled(named, timer: Self.smoke, status: behind), "a named lap")
        #expect(
            !ServerLevelGate.editTimesEnabled(
                Self.timing(["inhale", "hold"], excluded: 1), timer: Self.smoke, status: behind), "a flag")
        #expect(
            !ServerLevelGate.editTimesEnabled(
                Self.timing(["inhale"], marks: [RunMark(id: "m", at: 500)]), timer: Self.smoke, status: behind),
            "a mark")
        #expect(ServerLevelGate.editTimesEnabled(named, timer: Self.smoke, status: Self.status(4)))
    }

    /// Review F3 of https://github.com/Richard-Lynch/quickr/pull/474: the save is judged on the
    /// edit as it stands, not on the timing it was loaded from.
    @Test func aSaveIsGatedOnTheEditedResult() {
        func edit(_ types: [String?], excluded: Int? = nil) -> TimingDraft.Edit {
            TimingDraft.Edit(
                startedAt: 0,
                segments: types.enumerated().map { i, type in
                    .init(kind: .lap, step: nil, endedAt: (i + 1) * 1000, lapType: type, excluded: i == excluded)
                }, skipped: [], pauses: [])
        }
        let laps = Self.smoke.laps
        let behind = Self.status(3)
        let loaded = edit(["inhale", "hold", "exhale", "rest"])
        #expect(!loaded.needsLevel4(laps: laps), "rotation: leaving the types out says the same")
        #expect(ServerLevelGate.saveTimesEnabled(loaded, timer: Self.smoke, status: behind))
        // Hold removed: a level-3 server would save Inhale, Hold, Exhale.
        let removed = edit(["inhale", "exhale", "rest"])
        #expect(removed.needsLevel4(laps: laps))
        #expect(!ServerLevelGate.saveTimesEnabled(removed, timer: Self.smoke, status: behind))
        #expect(ServerLevelGate.saveTimesEnabled(removed, timer: Self.smoke, status: Self.status(4)))
        #expect(ServerLevelGate.saveTimesEnabled(removed, timer: Self.smoke, status: Self.status(nil)))
        // An added lap names nothing and rotates on either server; a flag always needs level 4.
        #expect(!edit(["inhale", "hold", nil]).needsLevel4(laps: laps))
        #expect(edit(["inhale", "hold"], excluded: 0).needsLevel4(laps: laps))
        #expect(edit(["inhale"]).needsLevel4(laps: []), "unknown lap types: any typed lap")
        #expect(!ServerLevelGate.saveTimesEnabled(edit(["inhale"]), timer: nil, status: behind))
    }

    /// While the server is behind, a save sends the level-3 shape: no `lap_type`, no `excluded`.
    @Test func aSaveToAnOlderServerSendsNoLevel4Field() throws {
        let edit = TimingDraft.Edit(
            startedAt: 0,
            segments: [.init(kind: .lap, step: nil, endedAt: 1000, lapType: "inhale", excluded: true)], skipped: [],
            pauses: [])
        func keys(_ dto: TimingEditDTO) throws -> Set<String> {
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(dto)) as? [String: Any]
            let segment = try #require((object?["segments"] as? [[String: Any]])?.first)
            return Set(segment.keys)
        }
        #expect(try keys(TimingEditDTO(edit, level4: false)) == ["kind", "step", "ended_at"])
        #expect(try keys(TimingEditDTO(edit)) == ["kind", "step", "ended_at", "lap_type", "excluded"])
        let plain = TimingDraft.Edit(
            startedAt: 0, segments: [.init(kind: .lap, step: nil, endedAt: 1000)], skipped: [], pauses: [])
        #expect(try keys(TimingEditDTO(plain)) == ["kind", "step", "ended_at"], "unset fields aren't sent")
    }
}
