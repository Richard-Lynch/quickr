import Foundation
import QuickrCore
import QuickrData
import QuickrTestSupport
import Testing

/// The Overview's Timing section (timers.md §9, §11.2): complete runs only for best, median and
/// mean, "(all runs)" on the line, retired steps marked, an empty state for a timed topic.
@Suite struct TimingOverviewTextTests {
    static func decode(_ json: String) throws -> TopicTimingDTO {
        try WireCoding.decoder().decode(TopicTimingDTO.self, from: Data(json.utf8))
    }

    /// Three runs, two complete: best 4:00, median 4:30, mean 4:40 differ; a retired step.
    static let three = """
        {"runs": 3, "complete_runs": 2, "excluded_runs": 0,
         "total": {"best_ms": 240000, "median_ms": 270000, "mean_ms": 280000},
         "steps": [
           {"key": "shower", "label": "Shower", "current": true, "done": 3, "skipped": 0,
            "best_ms": 120000, "median_ms": 150000, "mean_ms": 150000},
           {"key": "dress", "label": "Dress", "current": true, "done": 2, "skipped": 1,
            "best_ms": 60000, "median_ms": 75000, "mean_ms": 75000},
           {"key": "prep", "label": "Old prep", "current": false, "done": 1, "skipped": 0,
            "best_ms": 30000, "median_ms": 30000, "mean_ms": 30000}],
         "lap_types": [],
         "laps": {"runs_with_laps": 1, "median_ms": 15000, "mean_ms": 15000},
         "paused": {"runs_with_pauses": 0, "median_ms": null},
         "series": [
           {"entry_id": "0a000000-0000-4000-8000-000000000001", "captured_at": "2026-03-04T11:05:30Z",
            "started_at": "2026-03-04T11:00:00Z", "active_ms": 3725000, "paused_ms": 0, "complete": true, "steps": {},
            "lap_types": {}, "excluded": false, "counted_ms": 0, "cycles": 0}]}
        """

    @Test func bestMedianAndMeanAreOverCompleteRuns() throws {
        let text = TimingOverviewText(try Self.decode(Self.three))
        #expect(text.best == "4:00")
        #expect(text.median == "4:30")
        #expect(text.mean == "4:40")
        #expect(text.completeNote == "Best, median and mean over complete runs: 2 of 3 runs")
        #expect(TimingOverviewText.lineTitle(.week) == "Average run per week (all runs)")
        let point = text.points.first?.activeMs
        #expect(point == 3_725_000)
        #expect(TimingOverviewText.duration(3_725_000) == "1:02:05", "h:mm:ss from an hour")
    }

    /// The PWA's `totalsByBucket`: every run, by the bucket it ended in (local midnight, Monday,
    /// the 1st), the floored mean with min and max.
    @Test func runTimesAverageByBucket() throws {
        func point(_ end: String, _ ms: Int) -> String {
            #"{"entry_id": "0a000000-0000-4000-8000-000000000001", "captured_at": "\#(end)", "started_at": "\#(end)", "active_ms": \#(ms), "paused_ms": 0, "complete": false, "steps": {}, "lap_types": {}, "excluded": false, "counted_ms": 0, "cycles": 0}"#
        }
        let series = [
            point("2026-03-02T09:00:00Z", 100), point("2026-03-02T21:00:00Z", 201),  // Monday
            point("2026-03-08T09:00:00Z", 300),  // Sunday, same week
            point("2026-03-09T09:00:00Z", 400),  // next Monday
        ].joined(separator: ",")
        let head = Self.three.components(separatedBy: #""series":"#)[0]
        let json = head + #""series": [\#(series)]}"#
        let text = TimingOverviewText(try Self.decode(json))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = text.totals(by: .day, calendar: calendar)
        let dayMeans: [Int] = days.map(\.meanMs)
        #expect(dayMeans == [150, 300, 400], "100 and 201: floor(301 / 2)")
        let weeks = text.totals(by: .week, calendar: calendar)
        let weekMeans: [Int] = weeks.map(\.meanMs)
        let weekCounts: [Int] = weeks.map(\.count)
        #expect(weekMeans == [200, 400])
        #expect(weekCounts == [3, 1])
        let first = try #require(weeks.first)
        let firstRange: [Int] = [first.minMs, first.maxMs]
        #expect(firstRange == [100, 300])
        let months = text.totals(by: .month, calendar: calendar)
        let monthCounts: [Int] = months.map(\.count)
        #expect(monthCounts == [4])
    }

    /// `stepsByBucket`: each step's mean per run in the bucket, a run without the step as 0.
    @Test func timePerStepStacksByBucket() throws {
        let series = [
            #"{"entry_id": "0a000000-0000-4000-8000-000000000001", "captured_at": "2026-03-02T09:00:00Z", "started_at": "2026-03-02T08:00:00Z", "active_ms": 300, "paused_ms": 0, "complete": true, "steps": {"dress": 100, "shower": 200}, "lap_types": {}, "excluded": false, "counted_ms": 0, "cycles": 0}"#,
            #"{"entry_id": "0a000000-0000-4000-8000-000000000002", "captured_at": "2026-03-02T19:00:00Z", "started_at": "2026-03-02T18:00:00Z", "active_ms": 101, "paused_ms": 0, "complete": false, "steps": {"shower": 101}, "lap_types": {}, "excluded": false, "counted_ms": 0, "cycles": 0}"#,
        ].joined(separator: ",")
        let head = Self.three.components(separatedBy: #""series":"#)[0]
        let text = TimingOverviewText(try Self.decode(head + #""series": [\#(series)]}"#))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = text.stepTotals(by: .day, calendar: calendar)
        #expect(days.count == 1)
        let day = try #require(days.first)
        let keys: [String] = day.meanMs.map(\.key)
        let means: [Int] = day.meanMs.map(\.ms)
        #expect(keys == ["shower", "dress"], "in the steps' order")
        #expect(means == [150, 50], "floor(301 / 2); dress 100 and 0")
    }

    /// A typed topic (content-display.md §4.1): one card per lap type in the server's order, and
    /// `lapTypesByBucket` with a run lacking a type counting 0. Keys that are special elsewhere
    /// (`constructor` on a JS object) are plain keys, and a lap type `run` never reads step `run`.
    @Test func lapTypeCardsAndTimePerLapType() throws {
        let rows = """
            "lap_types": [
              {"key": "run", "label": "Run", "laps": 3, "best_ms": 45000, "median_ms": 60000, "mean_ms": 58333,
               "target_ms": null, "runs_met": 0},
              {"key": "constructor", "label": "Constructor", "laps": 1, "best_ms": 20000, "median_ms": 20000,
               "mean_ms": 20000, "target_ms": null, "runs_met": 0},
              {"key": "old", "label": "Old", "laps": 0, "best_ms": null, "median_ms": null, "mean_ms": null,
               "target_ms": null, "runs_met": 0}],
            """
        let series = [
            #"{"entry_id": "0a000000-0000-4000-8000-000000000001", "captured_at": "2026-03-02T09:00:00Z", "started_at": "2026-03-02T08:00:00Z", "active_ms": 300, "paused_ms": 0, "complete": true, "steps": {"run": 999}, "lap_types": {"run": 100, "constructor": 20000}, "excluded": false, "counted_ms": 0, "cycles": 0}"#,
            #"{"entry_id": "0a000000-0000-4000-8000-000000000002", "captured_at": "2026-03-02T19:00:00Z", "started_at": "2026-03-02T18:00:00Z", "active_ms": 101, "paused_ms": 0, "complete": false, "steps": {}, "lap_types": {"run": 101}, "excluded": false, "counted_ms": 0, "cycles": 0}"#,
            #"{"entry_id": "0a000000-0000-4000-8000-000000000003", "captured_at": "2026-03-03T19:00:00Z", "started_at": "2026-03-03T18:00:00Z", "active_ms": 50, "paused_ms": 0, "complete": true, "steps": {}, "lap_types": {}, "excluded": false, "counted_ms": 0, "cycles": 0}"#,
        ].joined(separator: ",")
        let head = Self.three.components(separatedBy: #""lap_types": [],"#)[0]
        let rest = Self.three.components(separatedBy: #""lap_types": [],"#)[1].components(separatedBy: #""series":"#)[0]
        let text = TimingOverviewText(try Self.decode(head + rows + rest + #""series": [\#(series)]}"#))
        let cards = text.lapTypes.map { [$0.key, $0.label, $0.laps, $0.median, $0.best, $0.mean] }
        #expect(
            cards == [
                ["run", "Run", "3 laps", "1:00", "0:45", "0:58"],
                ["constructor", "Constructor", "1 lap", "0:20", "0:20", "0:20"],
                ["old", "Old", "0 laps", "—", "—", "—"],
            ])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = text.lapTypeTotals(by: .day, calendar: calendar)
        let keys: [[String]] = days.map { $0.meanMs.map(\.key) }
        let means: [[Int]] = days.map { $0.meanMs.map(\.ms) }
        let counts: [Int] = days.map(\.count)
        #expect(keys == [["run", "constructor"], []], "the cards' order; a day without typed laps is an empty bar")
        #expect(means == [[100, 10000], []], "floor(201 / 2); constructor 20000 and 0")
        #expect(counts == [2, 1])
        let point = try #require(days.first?.point)
        #expect(point.optionCounts == ["run": 100, "constructor": 10000])
        #expect(point.mean == nil && point.count == 2)
        let steps = text.stepTotals(by: .day, calendar: calendar).first?.meanMs.map(\.ms)
        #expect(steps == [499], "step run is its own key: floor(999 / 2)")
    }

    @Test func stepsShowMedianBestRetiredAndSkipped() throws {
        let text = TimingOverviewText(try Self.decode(Self.three))
        let labels = text.steps.map(\.label)
        #expect(labels == ["Shower", "Dress", "Old prep"])
        let retired = text.steps.map(\.retired)
        #expect(retired == [false, false, true])
        let dress = try #require(text.steps.dropFirst().first)
        #expect(dress.median == "1:15")
        #expect(dress.best == "1:00")
        #expect(dress.counts == "2 runs · skipped 1×")
        #expect(dress.share == 0.5)
        let shower = try #require(text.steps.first)
        #expect(shower.share == 1)
        #expect(shower.bestShare == 0.8)
        #expect(text.lapMedian == "0:15")
        #expect(text.pausedMedian == "—")
        #expect(text.lapTypes.isEmpty, "untyped laps only: the v1 lap tiles")
    }

    @Test func theFixtureDecodesAndShows() throws {
        let body = try #require(try Fixtures.api("getTopicTiming").body)
        let timing = try WireCoding.decoder().decode(TopicTimingDTO.self, from: body)
        guard case .stats(let text) = TimingOverviewText.shown(timing, timed: true) else {
            Issue.record("not shown")
            return
        }
        #expect(text.median == "5:00")
        #expect(text.runsWithPauses == "1")
    }

    @Test func noRunsIsEmptyForATimedTopicAndHiddenOtherwise() throws {
        let body = try #require(try Fixtures.api("getTopicTiming.untimed").body)
        let none = try WireCoding.decoder().decode(TopicTimingDTO.self, from: body)
        #expect(TimingOverviewText.shown(none, timed: true) == .empty)
        #expect(TimingOverviewText.shown(none, timed: false) == .hidden)
        #expect(TimingOverviewText.shown(nil, timed: false) == .hidden)
    }
}
