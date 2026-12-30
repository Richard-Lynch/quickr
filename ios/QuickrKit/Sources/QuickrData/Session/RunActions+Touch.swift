import Foundation
import QuickrCore

// run-epic.md §3.1 (M2-1, https://github.com/Richard-Lynch/quickr/issues/444): where a run
// control's touch enters `RunLatency`. The views call these first in their actions, before any
// `Task`, so the hop to the write is inside the measure.

extension RunActions {
    /// A finger on `action`, one of a run's buttons on `surface` ("run.button", "home.card").
    /// Only the actions that write at once open a measure: one behind a confirmation or a sheet
    /// would count the time the user takes.
    public nonisolated static func touched(_ action: RunAction, surface: String) {
        switch action.kind {
        case .start, .next, .lap, .skip, .pause, .resume, .stop: RunLatency.shared.touchDown(surface)
        default: break
        }
    }

    /// A press, a slide or a lift on the hold pad that asks for a lap type.
    public nonisolated static func padTouched() { RunLatency.shared.touchDown("run.pad") }
}
