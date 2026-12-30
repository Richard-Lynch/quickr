import Foundation
import QuickrCore
import QuickrTestSupport
import Testing

@testable import QuickrData

/// run-epic.md §2.9, stream 6: the hold pad's gesture model driving the real writer and outbox
/// (`HoldPadWriter` over `RunActions.pad`). The grace window's re-press (O4) and the Undo chip are
/// each a `remove` of a lap the pad wrote a moment before.
extension RunActionsTests {
    static let smoke = [
        TopicTimer.LapType(key: "inhale", label: "Inhale"), TopicTimer.LapType(key: "hold", label: "Hold"),
        TopicTimer.LapType(key: "exhale", label: "Exhale"), TopicTimer.LapType(key: "rest", label: "Rest"),
    ]

    @MainActor private struct Pad {
        let h: OutboxHarness
        let actions: RunActions
        let writer = HoldPadWriter()
        var model = HoldPadModel(types: RunActionsTests.smoke.map(\.key))
        var at = HoldPadModel.Point(x: 0, y: 0)

        init() throws {
            h = try OutboxHarness()
            try h.timed(steps: [], laps: RunActionsTests.smoke)
            actions = RunActionsTests.real(h, clock: Clock())
        }

        var reader: HoldPadWriter.Reader {
            let h = h
            return HoldPadWriter.Reader(
                run: { id in try h.localRun(id) }, open: { _ in try h.localRuns().first { $0.isOpen } })
        }

        @discardableResult
        func send(_ events: [HoldPadModel.Event]) async -> Bool {
            await writer.send(events, topic: h.ref, actions: actions, reader: reader).value
        }

        mutating func press(_ seconds: Double) async throws {
            let run = try h.localRuns().first { $0.isOpen }
            model.tick(ms(seconds))
            if model.graceToken == nil { writer.press(run: run?.id) }
            await send(model.press(at: at, time: ms(seconds), open: run?.state.open?.lapType))
        }

        /// A slow slide, 70 points on.
        mutating func slide(_ seconds: Double) async {
            at.x += 70
            await send(model.move(to: at, time: ms(seconds)))
        }

        mutating func lift(_ seconds: Double) async {
            await send(model.lift(time: ms(seconds)))
        }

        func run() throws -> LocalRun { try #require(try h.localRuns().single) }
        func sent() throws -> [RunEventInDTO] { try h.runItems.map { try h.payload($0).event } }
    }

    @Test("run-epic §2.9 · O4: a re-press inside the window removes Rest; Hold is one unbroken lap from its start")
    func testRepressInsideGraceWindowLeavesOneUnbrokenLap() async throws {
        var pad = try Pad()
        try await pad.press(0)
        await pad.slide(2)
        await pad.lift(5)
        let lifted = try pad.run()
        #expect(lifted.state.open?.lapType == "rest", "Rest is written at the lift")
        #expect(lifted.state.open?.startedAt == ms(5), "from the lift instant")

        try await pad.press(7)
        let sent = try pad.sent()
        #expect(sent.map(\.type) == ["start", "lap", "lap", "remove"])
        #expect(sent.compactMap(\.lapType) == ["hold", "rest"], "each lap names its type; Exhale was never sent")
        let resumed = try pad.run()
        #expect(resumed.state.open?.lapType == "hold")
        #expect(resumed.state.open?.startedAt == ms(2), "Hold's clock includes the seconds the finger was up")
        #expect(resumed.state.segments.map(\.lapType) == ["inhale"], "no Rest and no pause")
        #expect(resumed.state.pauses.isEmpty)
        #expect(pad.writer.failures == 0)

        // The press carries on: a slide opens Exhale, and the second lift has a window of its own.
        await pad.slide(8)
        await pad.lift(9)
        try await pad.press(10)
        #expect(try pad.run().state.open?.lapType == "exhale")
        #expect(try pad.sent().map(\.type) == ["start", "lap", "lap", "remove", "lap", "lap", "remove"])
    }

    @Test("run-epic §2.9 · no re-press: Rest stands from the lift instant, and the next press is a new Inhale")
    func testGraceExpiryKeepsRestAndTheNextPressStartsACycle() async throws {
        var pad = try Pad()
        try await pad.press(0)
        await pad.lift(3)
        try await pad.press(9)
        let run = try pad.run()
        #expect(try pad.sent().map(\.type) == ["start", "lap", "lap"])
        #expect(run.state.segments.map(\.lapType) == ["inhale", "rest"])
        #expect(run.state.segments.last?.startedAt == ms(3))
        #expect(run.state.open?.label == "Inhale 2")
    }

    @Test("run-epic §2.9 · the Undo chip removes the lap a slide opened; the stage before carries on")
    func testUndoRemovesTheSlidesLap() async throws {
        var pad = try Pad()
        try await pad.press(0)
        await pad.slide(2)
        await pad.send(pad.model.undoSlide(time: ms(3)))
        let run = try pad.run()
        #expect(try pad.sent().map(\.type) == ["start", "lap", "remove"])
        #expect(run.state.open?.lapType == "inhale")
        #expect(run.state.open?.startedAt == ms(0))
        #expect(run.state.segments.isEmpty)
    }

    @Test("run-epic §2.9 · a write that fails is counted, and the rest of the gesture writes nothing")
    func testAFailedPadWriteStopsTheGesture() async throws {
        var pad = try Pad()
        try await pad.press(0)
        let ok = await pad.send([.remove(token: 99, at: ms(1))])
        #expect(!ok, "no lap was written with that token")
        #expect(pad.writer.failures == 1)
        await pad.lift(2)
        #expect(try pad.sent().map(\.type) == ["start"], "nothing after the failure")
        #expect(pad.writer.failures == 2)
        // The next press starts clean: Inhale is still open, and its lift is written.
        try await pad.press(8)
        await pad.lift(9)
        #expect(try pad.sent().map(\.type) == ["start", "lap"])
        #expect(pad.writer.failures == 2)
    }
}
