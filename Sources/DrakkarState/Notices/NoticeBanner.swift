import DrakkarModel
import DrakkarServices
import Foundation

extension Notice {
    /// This notice, or the notices a burst folded in, oldest first.
    var unfolded: [Notice] {
        if case .burst(let burst) = content { burst.members } else { [self] }
    }

    /// The two lines of the macOS banner of this notice: where it comes from, then what it tells.
    var bannerLines: (title: String, body: String) {
        let place = [source.projectName, source.tabTitle].compactMap(\.self).joined(separator: " · ")
        switch content {
        case .agent(let notice): return (notice.place, notice.body)
        case .backlog(let notice): return (place, notice.notificationBody)
        default:
            let (what, detail) = content.bannerWords
            let told = [what, detail].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
            return place.isEmpty ? (what, detail ?? "") : (place, told)
        }
    }
}

extension NoticeContent {
    /// What the notice tells in words for a macOS banner, where Drakkar cannot draw its own view: its title
    /// and a detail.
    package var bannerWords: (title: String, detail: String?) {
        switch self {
        case .agent(let notice): (notice.place, notice.body)
        case .backlog(let notice): (notice.title, notice.detail)
        case .flow(let notices): (notices.last?.title ?? "", notices.last?.detail)
        case .workspace(let notice): (notice.title, notice.detail)
        case .teardown(let notice): (notice.title, notice.detail)
        case .sharedFiles(let conflict): (conflict.title, conflict.detail)
        case .hookServer(let kind): Self.words(of: kind)
        case .project(let notice): Self.words(of: notice)
        case .review(let notice): Self.words(of: notice)
        case .agentFilesCarry(let carry):
            ("Synced files updated: \(carry.carry.carried.count)", AgentFileWording.carried(carry))
        case .welcome(let message): (message, nil)
        case .update(let update): ("Drakkar \(update.version) is available", nil)
        case .gitAction(let report): (report.title, report.detail)
        case .projectsReport(let report): (report.title, report.lines.map(\.shown).joined(separator: "\n"))
        case .branchesDeleted(let result):
            ("Deleted \(result.deleted.count == 1 ? "1 branch" : "\(result.deleted.count) branches")", nil)
        case .branchesRestored(let result): ("Branches not all restored", result.failureLines.joined(separator: "\n"))
        case .branchRenamed(let result): (result.title, result.detail)
        case .copied(let title, let detail): (title, detail)
        case .terminal(let title, let body): (title, body)
        case .command(let command): (command.title, command.alert)
        case .setupFailed(let notice):
            (notice.title, [notice.detail, notice.error].compactMap(\.self).joined(separator: "\n"))
        case .languageServer(.notInstalled(let name, let message)): ("\(name) is not installed", message)
        case .languageServer(.stopped(let name, let reason)): ("\(name) stopped", reason)
        case .flowDeleted(let deletion): (deletion.title, deletion.detail)
        case .excludedFolders(let undo): (undo.title, nil)
        case .placeRemoved(let removed): (removed.title, nil)
        case .projectRemoved(let removed): (removed.title, removed.detail.isEmpty ? nil : removed.detail)
        case .purgeLeftover(let leftover): (leftover.title, leftover.detail)
        case .tasksDeleted(let items):
            (
                items.count == 1 ? "Task deleted" : "Tasks deleted: \(items.count)",
                items.map(\.task.title).joined(separator: ", ")
            )
        case .message(let message): (message.title, message.detail)
        case .automation(let notice): notice.words
        case .machine(let notice): notice.words
        case .burst(let burst):
            ("\(burst.members.last?.source.agent?.name ?? "The agent") made changes", nil)
        }
    }

    private static func words(of kind: HookServerNotice.Kind) -> (String, String?) {
        switch kind {
        case .lost(let agent):
            (
                "Drakkar lost touch with \(agent?.name ?? "agents")",
                "The hook server stopped; statuses and flow checks pause."
            )
        case .listeningAgain:
            ("Listening again", "Agents started earlier still use the old address: restart them to see their status.")
        case .toolsUnreachable(let agent, _): ("\(agent.name) can’t use Drakkar’s tools", nil)
        }
    }

    private static func words(of notice: ProjectNotice) -> (String, String?) {
        switch notice {
        case .gitInitialized(let branch): ("Initialized git", "Branch \(branch) · nothing committed yet")
        case .failure(let title, let detail), .done(let title, let detail): (title, detail)
        case .fetchFailed(let lines): ("Fetch failed", lines.joined(separator: "\n"))
        case .operationStopped(let operation): (OperationText.stopTitle(operation), OperationText.sentence(operation))
        case .removedMerged(let title, _, _): (title, nil)
        case .removedCopies(let title, let detail, _): (title, detail)
        case .fileRename(let outcome): (outcome.title, outcome.text)
        case .filesSent(let notice): (notice.title, notice.text)
        case .ignoreAdded(let notice): (notice.title, notice.line)
        }
    }

    private static func words(of notice: ReviewNotice) -> (String, String?) {
        switch notice {
        case .pushed(let remote, let local): ("Pushed \(remote) to origin", "from \(local)")
        case .merged(let name, let target, _, _, _, _, _, _, _): ("Merged \(name) into \(target)", nil)
        case .failure(let title, let detail), .done(let title, let detail), .rolledBack(let title, let detail):
            (title, detail)
        case .keptAgentFiles(let title, let detail, _, _): (title, detail)
        case .deleted(let title, let detail, _, _, _): (title, detail)
        case .changedOnDisk(let path): ("File changed on disk — diff refreshed", path)
        case .groupFinished(let report): (report.title, report.reason)
        case .mergeOffline(let machine):
            (ReviewWording.mergeOffline(machine), ReviewWording.mergeOfflineDetail(machine))
        }
    }
}
