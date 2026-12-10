import AppKit
import DrakkarCore
import DrakkarState

/// Restart now of an update's notice.
///
/// It asks first while agents work, counted as Quit Drakkar? counts them; with nothing busy it restarts at once.
@MainActor
package enum UpdateRestart {
    /// The question's title.
    package static let title = "Restart to update?"

    /// Restarts into the downloaded update, after asking over `window` while agents or background tasks work.
    static func confirm(store: AppStore, updates: AppUpdates, in window: NSWindow?) {
        Task {
            if store.hasAgentCopies { await store.refreshWorkingCopies(timeout: .seconds(1)) }
            guard store.shouldConfirmQuit, let window = window ?? AppScreens.frontWindow else {
                updates.restart()
                return
            }
            ask(store: store, updates: updates, in: window)
        }
    }

    private static func ask(store: AppStore, updates: AppUpdates, in window: NSWindow) {
        let places = store.busyPlaces
        let note = store.workingCopiesNote
        let tasks = store.activities.running
        let confirmation = BusyAgentsDialog(
            title: title,
            consequence: consequence(places: places, note: note, tasks: tasks.count),
            places: places,
            action: "Restart",
            note: note,
            tasks: tasks
        )
        let dialog = confirmation.dialog
        let stay: () -> Void = { [weak dialog] in dialog?.close() }
        let restart: () -> Void = { [weak dialog] in
            dialog?.close()
            updates.restart()
        }
        confirmation.cancel.onPress = stay
        dialog.onCancel = stay
        confirmation.confirm.onPress = restart
        dialog.onDefault = restart
        window.makeKeyAndOrderFront(nil)
        dialog.show(in: window)
    }

    /// What restarting does: to the agents, whose sessions can be resumed, or to the background activities alone.
    static func consequence(places: [BusyPlace], note: String?, tasks: Int) -> String {
        BusyAgentsDialog.consequence(
            "Restarting",
            resumed: "after the update",
            places: places,
            note: note,
            tasks: tasks
        )
    }
}
