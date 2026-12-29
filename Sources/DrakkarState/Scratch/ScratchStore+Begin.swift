import DrakkarModel
import DrakkarProtocol
import Foundation

enum PaneBeginning {
    case begun(PaneModel)
    case refused(AgentBeginRefusal)
}

extension ScratchStore {
    func begin(_ agent: AgentKind, prompt: String?, model: String?) async -> PaneBeginning {
        await beginBehind(agent, on: prompt.map(ScratchTab.Request.task) ?? .newSession, model: model)
    }

    func goOn(withSession id: String, title: String?, model: String?) async -> PaneBeginning {
        guard let session = record(ofSession: id) else {
            return .refused(AgentBeginRefusal(.notStarted, "This chat isn't in Scratch on your Mac any more."))
        }
        guard let tab = tabs.first(where: { $0.session == id }) else {
            return await beginBehind(session.agent, on: .resume(session), model: model) { tab in
                tab.session = id
                tab.sessionTitle = title ?? session.known?.title
            }
        }
        if let pane = tab.pane, tab.screen == .running || tab.screen == .starting { return .begun(pane) }
        tab.model = model
        await tab.begin(.resume(session))?.value
        return beginning(of: tab)
    }

    private func beginBehind(
        _ agent: AgentKind,
        on request: ScratchTab.Request,
        model: String?,
        prepare: (ScratchTab) -> Void = { _ in }
    ) async -> PaneBeginning {
        let tab = ScratchTab(kind: .agent, machine: nil, store: self)
        tab.pickedAgent = agent
        tab.model = model
        prepare(tab)
        await open(tab, on: request, activating: false)?.value
        let beginning = beginning(of: tab)
        if case .refused = beginning { close(tab) }
        return beginning
    }

    private func beginning(of tab: ScratchTab) -> PaneBeginning {
        if let pane = tab.pane {
            pane.launch.startsUnseen = true
            return .begun(pane)
        }
        guard let failure = tab.startFailure else {
            return .refused(AgentBeginRefusal(.notStarted, "The tab was closed on your Mac before its agent started."))
        }
        let words = "\(tab.didNotStartTitle): \(failure.reason)."
        if case .folderNotFound = failure { return .refused(AgentBeginRefusal(.folderMissing, words)) }
        return .refused(AgentBeginRefusal(.notStarted, words))
    }
}
