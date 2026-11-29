import Foundation
import QuickrCore
import QuickrTestSupport
import Synchronization
import Testing

@testable import QuickrData

/// lap-move.md §3.6, §5.2 (B3): the scheduler's move-proof fired record. An alert is remembered by
/// `(run, opener event id, alert key)`, so a move or a backdated pause that puts a fired alert's
/// instant back in the future doesn't fire it again, and a move earlier never schedules an alert
/// at or before the confirm.
@Suite(.timeLimit(.minutes(1))) struct RunAlertFiredRecordTests {
    typealias K = RunAlertKit

    let center = FakeNotificationCenter()
    let clock = FakeClock(K.date(K.at(12)))

    func scheduler(_ ledger: RunAlertScheduler.LedgerStore = .memory) -> RunAlertScheduler {
        RunAlertScheduler(center: center, now: { [clock] in clock.now() }, ledger: ledger)
    }

    func input(_ run: LocalRun) -> RunAlertScheduler.Input {
        RunAlertScheduler.Input(
            serverId: K.serverId, subjects: [RunAlertScheduler.Subject(run: run, timer: K.timer, topicName: "Intervals")])
    }

    func now(_ seconds: Double) { clock.set(K.date(K.at(seconds))) }

    func pendingMs() -> [String: Int] {
        Dictionary(
            uniqueKeysWithValues: center.withState { $0.pending }.map {
                ($0.id, Int(($0.date!.timeIntervalSince1970 * 1000).rounded()))
            })
    }

    static let half = "quickr.alert.\(RunAlertKit.runId).l1.half"
    static let go = "quickr.alert.\(RunAlertKit.runId).l1.go"

    /// A move of Rest 1's start (the lap `l1`) to `seconds`, made at `madeAt`.
    static func move(_ id: String, to seconds: Double, madeAt: Double) -> RunEvent {
        RunEvent(id: id, type: .move, at: K.at(madeAt), target: "l1", to: K.at(seconds))
    }

    @Test("B3 · a later move doesn't re-fire: Half way fired at 40 s; Rest 1's start moved 10 s later")
    func laterMoveDoesNotRefire() async throws {
        let scheduler = scheduler()
        await scheduler.reconcile(input(try K.resting()))
        #expect(pendingMs() == [Self.half: K.at(40), Self.go: K.at(70)])
        now(45)  // Half way fired at 40 s
        let moved = try K.resting([Self.move("m1", to: 20, madeAt: 45)])
        #expect(moved.state.open?.startedAt == K.at(20), "Half way would now be at 50 s, after now")
        await scheduler.reconcile(input(moved))
        #expect(pendingMs() == [Self.go: K.at(80)], "Go moves with the start; Half way isn't planned again")
        #expect(await scheduler.fired == [Self.half])
    }

    @Test("B3 · a move earlier schedules nothing at or before the confirm, and a move back doesn't fire it")
    func earlierMoveSkipsPastAlerts() async throws {
        let scheduler = scheduler()
        await scheduler.reconcile(input(try K.resting()))
        now(36)
        // Rest 1's start moved from 10 s to 5 s: Half way at 35 s is already past.
        let earlier = try K.resting([Self.move("m1", to: 5, madeAt: 36)])
        await scheduler.reconcile(input(earlier))
        #expect(pendingMs() == [Self.go: K.at(65)], "nothing at or before the confirm")
        #expect(center.withState { $0.added }.allSatisfy { $0.fireAt! > K.date(K.at(36)) })
        #expect(await scheduler.fired == [Self.half], "recorded: it would only fire late")
        // Moved back to 10 s at 37 s: Half way at 40 s is in the future again, and stays unplanned.
        now(37)
        let back = try K.resting([Self.move("m1", to: 5, madeAt: 36), Self.move("m2", to: 10, madeAt: 37)])
        #expect(back.state.open?.startedAt == K.at(10))
        await scheduler.reconcile(input(back))
        #expect(pendingMs() == [Self.go: K.at(70)])
    }

    @Test("B3 · a backdated pause past a fired alert (alert_floor retired): the resume doesn't fire it again")
    func backdatedPauseDoesNotRefire() async throws {
        let scheduler = scheduler()
        await scheduler.reconcile(input(try K.resting()))
        now(45)  // Half way fired at 40 s; then "Pause earlier…" to 35 s, confirmed at 45 s
        await scheduler.reconcile(input(try K.resting([K.pause("p1", 35)])))
        #expect(pendingMs().isEmpty, "paused")
        now(55)  // resumed: Half way's instant is 40 + 20 = 60 s, after now
        await scheduler.reconcile(input(try K.resting([K.pause("p1", 35), K.resume("r1", 55, pause: "p1")])))
        #expect(pendingMs() == [Self.go: K.at(90)])
    }

    @Test("B3 · the record outlives a relaunch: a new scheduler over the same ledger doesn't re-fire")
    func recordOutlivesRelaunch() async throws {
        let box = Mutex<RunAlertScheduler.Ledger?>(nil)
        let ledger = RunAlertScheduler.LedgerStore(
            load: { box.withLock { $0 } }, save: { value in box.withLock { $0 = value } })
        await scheduler(ledger).reconcile(input(try K.resting()))
        #expect(box.withLock { $0?.scheduled.keys.sorted() } == [Self.go, Self.half])
        // The process ends; Half way is delivered at 40 s (gone from the pending list); a pause
        // backdated to 35 s is written by another surface while the app isn't running.
        center.withState { $0.pending.removeAll { $0.id == Self.half } }
        now(55)
        let relaunched = scheduler(ledger)
        await relaunched.reconcile(input(try K.resting([K.pause("p1", 35), K.resume("r1", 55, pause: "p1")])))
        #expect(pendingMs() == [Self.go: K.at(90)])
        #expect(await relaunched.fired == [Self.half])
    }

    @Test("B3 · the record is capped, oldest first")
    func capped() {
        var ledger = RunAlertScheduler.Ledger()
        ledger.record((0..<(RunAlertScheduler.Ledger.capacity + 3)).map { "id\($0)" })
        ledger.record(["id5"])
        #expect(ledger.fired.count == RunAlertScheduler.Ledger.capacity)
        #expect(ledger.fired.first == "id3")
    }
}
