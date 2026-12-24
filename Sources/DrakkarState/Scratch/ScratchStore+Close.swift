import DrakkarModel
import Foundation

package enum ScratchDialog: Hashable, Sendable {
    /// Programs run in the shells of these tabs; the busy ones of the same close are asked about after.
    case closeTabs(TabCloseRequest)
    /// The agents of these tabs are busy: closing stops them, whatever the settings say of a project's tabs.
    case close(CloseRequest)
}

extension ScratchStore {
    package var askBeforeClosingRunningPane: Bool {
        app?.settings.askBeforeClosingRunningPane ?? true
    }

    package func runningPrograms(in tab: ScratchTab, foregrounds: [UUID: PaneForeground]) -> TabPrograms? {
        TabPrograms(
            tabID: tab.id,
            panes: tab.pane.map { [$0] } ?? [],
            foregrounds: foregrounds,
            commandLines: services.commandLines
        )
    }

    /// Closes `closing`: idle tabs at once, those with running programs and busy ones after their questions.
    ///
    /// The programs' question comes first. While a question is open, nothing closes.
    ///
    /// - Parameters:
    ///   - closing: The tabs.
    ///   - origin: What the user pressed, which names the question.
    ///   - foregrounds: What runs in the tabs' terminals, by pane id; a pane left out is at the prompt.
    package func requestClose(
        _ closing: [ScratchTab],
        origin: TabCloseRequest.Origin,
        foregrounds: [UUID: PaneForeground]
    ) {
        guard dialog == nil else { return }
        let idle = closing.filter { !$0.isBusy }
        let programs =
            askBeforeClosingRunningPane ? idle.compactMap { runningPrograms(in: $0, foregrounds: foregrounds) } : []
        let running = Set(programs.map(\.tabID))
        let busy = closing.filter(\.isBusy).map(\.id)
        let then = busy.isEmpty ? nil : CloseRequest(tabIDs: busy)
        dialog =
            programs.isEmpty
            ? then.map(ScratchDialog.close)
            : .closeTabs(TabCloseRequest(tabs: programs, origin: origin, then: then))
        for tab in idle where !running.contains(tab.id) { close(tab) }
    }

    /// Answers the question about running programs; the question about the busy tabs comes after it, whatever the
    /// answer.
    package func answerCloseTabs(close closes: Bool, dontAskAgain: Bool) {
        guard case .closeTabs(let request) = dialog else { return }
        guard closes else {
            dialog = request.then.map(ScratchDialog.close)
            return
        }
        if dontAskAgain { app?.settingsApp.stopAskingBeforeClosingPane() }
        let tabs = request.tabs.compactMap { tab(id: $0.tabID) }
        // An agent typed in the shell may have begun to work while the question was open.
        let nowBusy = tabs.filter(\.isBusy).map(\.id)
        let left = (request.then?.tabIDs ?? []) + nowBusy
        dialog = left.isEmpty ? nil : .close(CloseRequest(tabIDs: left))
        for tab in tabs where !nowBusy.contains(tab.id) { close(tab) }
    }

    package func answerClose(stops: Bool) {
        guard case .close(let request) = dialog else { return }
        dialog = nil
        guard stops else { return }
        for tab in request.tabIDs.compactMap(tab(id:)) { close(tab) }
    }

    func dropFromDialog(_ id: UUID) {
        switch dialog {
        case .closeTabs(var request)
        where request.tabs.contains { $0.tabID == id } || request.then?.tabIDs.contains(id) == true:
            request.tabs.removeAll { $0.tabID == id }
            request.then?.tabIDs.removeAll { $0 == id }
            if request.then?.tabIDs.isEmpty == true { request.then = nil }
            dialog = request.tabs.isEmpty ? request.then.map(ScratchDialog.close) : .closeTabs(request)
        case .close(var request) where request.tabIDs.contains(id):
            request.tabIDs.removeAll { $0 == id }
            dialog = request.tabIDs.isEmpty ? nil : .close(request)
        default:
            break
        }
    }
}
