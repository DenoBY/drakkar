import DrakkarCore
import DrakkarServices
import Foundation

/// A notice about the hook server, in one window (`Errors.dc.html`, "Drakkar потерял связь с claude").
package struct HookServerNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// The server stopped listening and could not get its port back: no statuses, no flow
        /// checks. It stays until Restart listening or ×.
        case lost
        /// Restart listening went through while agents started before it still run with the old
        /// address.
        case listeningAgain
    }

    package let id = UUID()
    package let kind: Kind
    /// The window that shows it: the key one when it was raised; `nil` while no window was open,
    /// and then the first window that opens shows it.
    package let windowID: UUID?
}

extension AppStore {
    /// Follows the hook server losing its port for good, to say so in a window.
    func listenForHookOutages() {
        let outages = services.hookServer.outages
        tasks.append(
            Task { [weak self] in
                for await _ in outages {
                    self?.hookServerLost()
                }
            }
        )
    }

    private func hookServerLost() {
        hookNotice = HookServerNotice(kind: .lost, windowID: hookNoticeWindow())
    }

    /// Restart listening: the hook server takes a new port, the hook files and the flow plugins are
    /// written for it, and agents started from now on reach it.
    ///
    /// Agents that already run keep the old address; when there are any, a notice says to restart
    /// them. When the server cannot listen at all, the notice that it is lost comes back.
    package func restartListening() async {
        hookNotice = nil
        let startedEarlier = projects.contains { project in
            project.tabs.contains { tab in
                tab.orderedPanes.contains { $0.kind == .claude && $0.exit == nil && $0.command != nil }
            }
        }
        let rebuilt = Task { [services, flows] in await Self.makeLauncher(services, flows: flows) }
        launcher = rebuilt
        let started = await rebuilt.value
        // Re-check after await: an outage or another restart may have come meanwhile.
        guard launcher == rebuilt, hookNotice == nil else { return }
        guard started != nil else {
            hookServerLost()
            return
        }
        if startedEarlier {
            hookNotice = HookServerNotice(kind: .listeningAgain, windowID: hookNoticeWindow())
        }
    }

    /// Removes the hook server notice `id`: closed with ×, faded, or acted on.
    package func dismissHookNotice(id: UUID) {
        guard hookNotice?.id == id else { return }
        hookNotice = nil
    }

    /// The hook server notice `window` shows: its own, or one whose window is gone, in the first window.
    package func hookNotice(in window: WindowModel) -> HookServerNotice? {
        guard let hookNotice else { return nil }
        if hookNotice.windowID == window.id { return hookNotice }
        let placed = hookNotice.windowID.map { id in windows.contains { $0.id == id } } ?? false
        return !placed && windows.first === window ? hookNotice : nil
    }

    /// The window a hook server notice goes to: the key one, else the first.
    private func hookNoticeWindow() -> UUID? {
        if let keyWindowID, windows.contains(where: { $0.id == keyWindowID }) { return keyWindowID }
        return windows.first?.id
    }
}
