#if DEBUG
import Foundation
import Synchronization

/// The browser of a scenario that asks for one (``Scenario/usesStandInBrowser``): no window opens, and each page Drakkar
/// opens is fetched as a browser would, its redirects followed, so a sign-in page that allows at once brings the code
/// back to Drakkar's listener.
nonisolated final class ScenarioBrowser: Sendable {
    private struct State {
        var opened: [URL] = []
        var holds = false
        var held: [URL] = []
    }

    private let state = Mutex(State())

    /// The pages Drakkar opened, in order.
    var opened: [URL] { state.withLock { $0.opened } }
    /// The pages opened while ``hold()`` kept them, not visited yet.
    var held: [URL] { state.withLock { $0.held } }

    /// Takes `page` as `NSWorkspace.open` does: at once, the visit following on its own.
    func open(_ page: URL) async -> Bool {
        let visitsNow = state.withLock { state in
            state.opened.append(page)
            if state.holds { state.held.append(page) }
            return !state.holds
        }
        if visitsNow { Self.visit(page) }
        return true
    }

    /// Keeps the pages opened from now on unvisited, as a user still on the sign-in page: Drakkar waits for them.
    func hold() {
        state.withLock { $0.holds = true }
    }

    /// Visits the held pages and every later one at once.
    func comeBack() {
        let pages = state.withLock { state in
            state.holds = false
            defer { state.held = [] }
            return state.held
        }
        pages.forEach(Self.visit)
    }

    /// Drops the held pages unvisited, as a user who closes the tab; later pages are still held.
    func closeTabs() {
        state.withLock { $0.held = [] }
    }

    private static func visit(_ page: URL) {
        Task.detached {
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            _ = try? await session.data(from: page)
        }
    }
}
#endif
