import DrakkarModel
import Foundation

extension AppNotices: AgentRequestPlace {
    func waits(_ id: UUID, about project: URL) -> Bool {
        preferences.preferences(for: project).commandsRequest?.id == id
    }

    func allow(_ id: UUID, about project: URL) async throws {
        guard let settings = settings(of: project), let asked = settings.snapshot().asked, asked.request.id == id
        else { throw AgentRequestGone() }
        try await settings.allow(asked)
    }

    func decline(_ id: UUID, about project: URL) async throws {
        if let settings = settings(of: project) { return try settings.decline(id) }
        guard waits(id, about: project) else { throw AgentRequestGone() }
        var entry = preferences.preferences(for: project)
        entry.commandsRequest = nil
        preferences.remember(entry)
    }

    func show(_ notice: AgentRequestNotice, from source: NoticeSource, in window: NoticeWindow?) {
        noticeCenter.post(.agentRequest(notice), category: .projectChanged, from: source, in: window)
    }

    private func settings(of project: URL) -> WorkspaceSettingsState? {
        appWindows.projectOrMember(at: project)?.settings
    }
}
