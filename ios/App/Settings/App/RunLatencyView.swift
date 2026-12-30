import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI
import UIKit

/// Settings ▸ Run latency (run-epic.md §3.1, M2-1, https://github.com/Richard-Lynch/quickr/issues/444):
/// how long this iPhone took from each run tap to the write, the screen, the Live Activity and
/// the widgets, since the app started. In every build, so a TestFlight phone can report it.
struct RunLatencyView: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var rows: [RunLatency.Row] = []
    @State private var notes: [String] = []
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Text(
                    "Start a run. Tap Lap about twenty times on each of: the run screen, the home card, "
                        + "the hold pad, and the Live Activity on the Lock Screen. Come back here without "
                        + "closing the app and tap Copy report."
                )
                .font(.qr(.footnote))
            }
            Section {
                LabeledContent("Server clock offset", value: "\(environment.runTicker.offsetMs) ms")
                    .accessibilityIdentifier("latency.offset")
            } header: {
                Text("Clocks")
            } footer: {
                Text(
                    "The app’s clocks add this to the iPhone’s clock; the Live Activity’s don’t, so the two "
                        + "differ by this much.")
            }
            Section("Milliseconds: median · p95 · worst") {
                if rows.isEmpty { Text("No taps measured yet.").foregroundStyle(.secondary) }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(row.interval.rawValue) · \(row.surface)").font(.qr(.body))
                        Text(Self.detail(row))
                            .font(.qr(.monoCaption))
                            .foregroundStyle(row.withinBudget == false ? Color.qr.danger : .qr.inkSoft)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                Button(copied ? "Copied" : "Copy report") {
                    UIPasteboard.general.string = report
                    copied = true
                }
                .accessibilityIdentifier("latency.copy")
                ShareLink("Share report", item: report)
                Button("Reset", role: .destructive) {
                    RunLatency.shared.reset()
                    refresh()
                }
                .accessibilityIdentifier("latency.reset")
            }
            if !notes.isEmpty {
                Section("Log") {
                    ForEach(Array(notes.reversed().enumerated()), id: \.offset) { _, note in
                        Text(note).font(.qr(.monoCaption))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .qrPaperBackground()
        .navigationTitle("Run latency")
        .task {
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func refresh() {
        rows = RunLatency.shared.rows()
        notes = RunLatency.shared.notes()
    }

    private static func detail(_ row: RunLatency.Row) -> String {
        let f = RunLatency.format
        let budget = row.interval.budgetMs.map { " · budget \(f($0))" } ?? ""
        return "n \(row.count) · \(f(row.medianMs)) · \(f(row.p95Ms)) · \(f(row.worstMs))\(budget)"
    }

    /// The numbers, what they were measured on, and the log. No names, addresses or tokens.
    private var report: String {
        let device = UIDevice.current
        return RunLatency.shared.report(extra: [
            "app=\(AppAboutSection.appVersion) ios=\(device.systemVersion) model=\(Self.model)",
            "server_offset_ms=\(environment.runTicker.offsetMs)",
            "live_activities=\(environment.liveActivities.isEnabled ? "on" : "off")",
            "last_activity_tap_flush=\(environment.lastActivityTapFlush ?? "-")",
        ])
    }

    /// "iPhone17,1".
    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
