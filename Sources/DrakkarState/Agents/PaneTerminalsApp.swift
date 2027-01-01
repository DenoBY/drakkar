import DrakkarModel
import Foundation

@MainActor
package protocol PaneTerminalsApp: TerminalPastesApp {
    var scratchTerminal: any ScratchTerminal { get }
    var inboxTerminals: any InboxTerminals { get }
    var hostTerminals: any HostLogTerminals { get }
    var terminalNotices: any TerminalNotices { get }
    var agentTyping: any AgentTyping { get }
    var terminalCovers: TerminalCovers { get }
}

extension AppStore: PaneTerminalsApp {
    package var scratchTerminal: any ScratchTerminal { scratch }
    package var inboxTerminals: any InboxTerminals { inboxPanes }
    package var hostTerminals: any HostLogTerminals { serverPlaces }
    package var terminalNotices: any TerminalNotices { appNotices }
    package var agentTyping: any AgentTyping { agentRuns }
    package var terminalCovers: TerminalCovers { appNotices.hostNotices.terminalCovers }
}

extension PaneTerminalsApp {
    /// The panes whose terminals go on: those of the open projects, the tabs of their places on servers too, the
    /// current ones of the Scratch tabs, the Inbox's sessions and the hosts' logs and shells.
    package var livePaneIDs: Set<UUID> {
        var alive = Set(windowsApp.projects.flatMap(\.placeGroup).flatMap(\.tabs).flatMap(\.orderedPanes).map(\.id))
        alive.formUnion(scratchTerminal.panes.map(\.id))
        alive.formUnion(inboxTerminals.allPanes.map(\.id))
        alive.formUnion(hostTerminals.hostLogs.allPanes.map(\.id))
        alive.formUnion(hostTerminals.hostShells.allPanes.map(\.id))
        return alive
    }
}

@MainActor
package protocol TerminalPastesApp: AnyObject {
    var activitiesApp: any ProjectActivitiesApp { get }
    var windowsApp: any ProjectWindowsApp { get }
    var placeStores: [ProjectStore] { get }
    var noticeCenter: NoticeCenter { get }
    var appNoticeWindow: NoticeWindow? { get }
}

extension AppStore: TerminalPastesApp {}

@MainActor
package protocol ScratchTerminal: AnyObject {
    var panes: [PaneModel] { get }
    func paneStarted(_ pane: PaneModel)
    func paneDidNotStart(_ pane: PaneModel, at date: Date)
    func paneExited(_ pane: PaneModel, code: Int32)
    func commandFinished(in pane: PaneModel)
    func paneRequestedClose(_ pane: PaneModel)
}

extension ScratchStore: ScratchTerminal {}

@MainActor
package protocol InboxTerminals: AnyObject {
    var allPanes: [PaneModel] { get }
    func paneStarted(_ pane: PaneModel)
    func paneDidNotStart(_ pane: PaneModel)
    func paneFocusChanged(_ pane: PaneModel, isFocused: Bool)
    func paneExited(_ pane: PaneModel, code: Int32)
}

extension InboxPanes: InboxTerminals {}

@MainActor
package protocol HostLogTerminals: AnyObject {
    var hostLogs: HostLogPanes { get }
    var hostShells: HostLogPanes { get }
}

extension ServerPlaces: HostLogTerminals {}

@MainActor
package protocol TerminalNotices: AnyObject {
    func terminalNotified(pane: PaneModel, in project: ProjectStore, title: String, body: String)
    func terminalRang(in pane: PaneModel)
}

extension AppNotices: TerminalNotices {}
