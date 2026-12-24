import DrakkarCore
import DrakkarModel
import DrakkarState

enum ScratchDialogs {
    static func make(_ asked: ScratchDialog, scratch: ScratchStore, hooks: WindowHooks) -> DialogView? {
        switch asked {
        case .closeTabs(let request): programs(request, scratch: scratch, hooks: hooks)
        case .close(let request): busy(request, scratch: scratch)
        }
    }

    private static func programs(_ request: TabCloseRequest, scratch: ScratchStore, hooks: WindowHooks)
        -> DialogView?
    {
        let closing = request.tabs.compactMap { programs in
            scratch.tab(id: programs.tabID).map { tab in
                ProjectDialogs.ClosingTab(glyph: tab.agent, name: scratch.title(of: tab), programs: programs)
            }
        }
        let answer = { [weak scratch] (closes: Bool, dontAskAgain: Bool) in
            guard let scratch else { return }
            scratch.answerCloseTabs(close: closes, dontAskAgain: dontAskAgain)
        }
        return ProjectDialogs.closeTabs(closing, origin: request.origin, hooks: hooks, answer: answer)
    }

    private static func busy(_ request: CloseRequest, scratch: ScratchStore) -> DialogView? {
        let tabs = request.tabIDs.compactMap(scratch.tab(id:))
        guard !tabs.isEmpty else { return nil }
        let isAlone = tabs.count == 1
        let confirmation = BusyAgentsDialog(
            title: isAlone ? "Close this tab?" : "Close \(tabs.count) tabs?",
            consequence: consequence(tabs),
            places: [],
            action: isAlone ? "Close tab" : "Close tabs",
            extra: tabs.map { tab in
                PlaceLine(
                    agent: tab.agent,
                    name: scratch.title(of: tab),
                    kind: .scratch,
                    status: tab.status,
                    word: tab.statusWord
                )
            }
        )
        let dialog = confirmation.dialog
        let keep = { [weak scratch] in
            guard let scratch else { return }
            scratch.answerClose(stops: false)
        }
        let stop = { [weak scratch] in
            guard let scratch else { return }
            scratch.answerClose(stops: true)
        }
        confirmation.cancel.onPress = keep
        dialog.onCancel = keep
        confirmation.confirm.onPress = stop
        dialog.onDefault = stop
        return dialog
    }

    /// What closing does to the agents; one typed in a shell leaves no session in the history of Scratch.
    static func consequence(_ tabs: [ScratchTab]) -> String {
        let stays = tabs.allSatisfy { $0.kind == .agent }
        guard tabs.count > 1 else {
            return "This agent stops." + (stays ? " Its session stays in the history, and you can resume it." : "")
        }
        return "These agents stop." + (stays ? " Their sessions stay in the history, and you can resume them." : "")
    }
}
