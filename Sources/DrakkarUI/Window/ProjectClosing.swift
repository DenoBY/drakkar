import AppKit
import DrakkarCore
import DrakkarState

/// Closing one project tab, as its × and the project menus do: busy agents and editor tabs not yet saved are asked
/// about first, then its terminals stop.
@MainActor
enum ProjectClosing {
    /// Closes `project`, asking first in `window` when its agents work.
    ///
    /// - Parameters:
    ///   - project: The project's tab.
    ///   - store: The app.
    ///   - hooks: The hooks of the project's window, which settle its editor tabs.
    ///   - window: Where the question shows; `nil` closes without asking.
    ///   - asking: False when the user already agreed to stop its agents, as Move to Trash warns of them.
    ///   - then: Runs once the project is closed; not when the user cancels.
    static func close(
        _ project: ProjectStore,
        store: AppStore,
        hooks: WindowHooks,
        in window: NSWindow?,
        asking: Bool = true,
        then: (() -> Void)? = nil
    ) {
        let places = asking ? store.busyPlaces(in: project) : []
        guard !places.isEmpty, let window else {
            closeAfterEditors(project, store: store, hooks: hooks, then: then)
            return
        }
        let confirmation = BusyAgentsDialog(
            title: "Close \(project.project.name)?",
            consequence: BusyAgentsDialog.consequence("Closing", resumed: "later", places: places),
            places: places,
            action: "Close"
        )
        let dialog = confirmation.dialog
        let cancel: () -> Void = { [weak dialog] in dialog?.close() }
        let confirm: () -> Void = { [weak dialog, weak project, weak store] in
            dialog?.close()
            guard let project, let store else { return }
            closeAfterEditors(project, store: store, hooks: hooks, then: then)
        }
        confirmation.cancel.onPress = cancel
        dialog.onCancel = cancel
        confirmation.confirm.onPress = confirm
        dialog.onDefault = confirm
        dialog.show(in: window)
    }

    static func mayCloseWindow(_ window: NSWindow, stopping places: [BusyPlace]) async -> Bool {
        guard !places.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            let confirmation = BusyAgentsDialog(
                title: "Close window?",
                consequence: BusyAgentsDialog.consequence("Closing", resumed: "later", places: places),
                places: places,
                action: "Close"
            )
            var isAnswered = false
            let answer: (Bool) -> Void = { [weak dialog = confirmation.dialog] mayClose in
                guard !isAnswered else { return }
                isAnswered = true
                dialog?.close()
                continuation.resume(returning: mayClose)
            }
            confirmation.cancel.onPress = { answer(false) }
            confirmation.dialog.onCancel = { answer(false) }
            confirmation.confirm.onPress = { answer(true) }
            confirmation.dialog.onDefault = { answer(true) }
            confirmation.dialog.onWindowClose = { answer(false) }
            confirmation.dialog.show(in: window)
        }
    }

    /// Settles the project's editor tabs as a window close does, then closes the project.
    private static func closeAfterEditors(
        _ project: ProjectStore,
        store: AppStore,
        hooks: WindowHooks,
        then: (() -> Void)?
    ) {
        guard let files = hooks.files else {
            store.appWindows.closeProject(project)
            then?()
            return
        }
        Task { [weak project, weak store] in
            guard let project, await files.beforeClose([project]) else { return }
            // Re-check after await: the project may have closed or moved meanwhile.
            guard let store, store.appWindows.window(of: project) != nil else { return }
            store.appWindows.closeProject(project)
            then?()
        }
    }
}
