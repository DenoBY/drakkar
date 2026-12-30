import DrakkarCore
import DrakkarModel
import Foundation

@testable import DrakkarState

/// Hands a test's closures what a machine store tells the app.
@MainActor
final class MachineEvents: MachineStoreDelegate {
    var reach: () -> Void = {}
    var syncConnections: (String) -> Void = { _ in }
    var renamed: (_ old: String, _ new: String) -> Void = { _, _ in }
    var removed: (SavedServer) -> Void = { _ in }
    var replaced: (HostID) -> Void = { _ in }

    func reachChanged() { reach() }
    func syncConnectionsChanged(of name: String) { syncConnections(name) }
    func serverRenamed(_ old: String, to new: String) { renamed(old, new) }
    func serverRemoved(_ server: SavedServer) { removed(server) }
    func hostReplaced(_ old: HostID) { replaced(old) }
}

/// Hands a test's closures what a sync of the connections asks and tells.
@MainActor
final class ConnectionsSyncEvents: ConnectionsSyncDelegate, ConnectionsSyncOutcomeDelegate {
    var placeRoot: (_ root: String, _ hostId: HostID) -> String? = { _, _ in nil }
    var changed: () -> Void = {}

    func placeRoot(ofProjectAt root: String, on hostId: HostID) -> String? { placeRoot(root, hostId) }
    func connectionsSyncChanged() { changed() }
}

/// The agents' terminals as Review reaches them, by a test's closures: none by default.
@MainActor
final class AgentTerminals: ReviewCenterDelegate {
    var send: (_ text: String, _ pane: PaneModel) -> Bool = { _, _ in false }
    var end: (_ pane: PaneModel, _ project: ProjectStore) -> Void = { _, _ in }

    func sendToAgent(_ text: String, in pane: PaneModel, of project: ProjectStore) -> Bool { send(text, pane) }
    func present(_ project: ProjectStore) {}
    func endAgent(in pane: PaneModel, of project: ProjectStore) { end(pane, project) }
    func foregrounds(in tabs: [TabModel]) -> [UUID: PaneForeground] { [:] }
}

/// Records the sounds and banners a notice center asks for, handing the rest to ``app`` when given.
@MainActor
final class NoticeEffects: NoticeDomain {
    private(set) var all: [NoticeEffect] = []
    /// The app whose problems and answers the center keeps; `nil` for none.
    weak var app: AppStore?
    /// Whether the app still plays and posts what is asked.
    private let performs: Bool

    init(performs: Bool = false) {
        self.performs = performs
    }

    /// The sounds asked for, in order.
    var sounds: [NotificationSound] {
        all.compactMap { effect in
            if case .sound(let sound) = effect { sound } else { nil }
        }
    }

    /// Records from now on what the notice center of `app` asks for.
    func follow(_ app: AppStore) {
        self.app = app
        app.noticeCenter.domain = self
    }

    var hasDevices = false
    var noticeProblems: [NoticeProblem] { app?.noticeProblems ?? [] }
    func canAct(on content: NoticeContent) -> Bool { app?.canAct(on: content) ?? true }

    func perform(_ effect: NoticeEffect) {
        all.append(effect)
        if performs { app?.perform(effect) }
    }

    func answered(_ notice: UUID) { app?.answered(notice) }
}
