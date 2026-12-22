import DrakkarModel
import Foundation

extension NoticeContent {
    static func words(of notice: ProjectNotice, in project: String?) -> NoticeWords {
        switch notice {
        case .gitInitialized(let branch):
            NoticeWords("Initialized git in \(project ?? "the project")", "Branch \(branch) · nothing committed yet")
        case .failure(let title, let detail), .done(let title, let detail): NoticeWords(title, detail)
        case .failureNamingProject(let title, let detail, _, _): NoticeWords(title, detail)
        case .fetchFailed(let lines): NoticeWords("Fetch failed", alert: lines.joined(separator: "\n"))
        case .operationStopped(let operation):
            NoticeWords(OperationText.stopTitle(operation), OperationText.sentence(operation))
        case .removedMerged(let title, _, _): NoticeWords(title)
        case .removedCopies(let title, let detail, _): NoticeWords(title, detail)
        case .fileRename(let outcome):
            NoticeWords(
                outcome.title,
                [outcome.text, outcome.note].compactMap(\.self).joined(separator: "\n"),
                alert: outcome.alert
            )
        case .filesSent(let sent): NoticeWords(sent.title, sent.text)
        case .ignoreAdded(let added): NoticeWords(added.title, code: added.line)
        }
    }

    static func words(of notice: ReviewNotice) -> NoticeWords {
        switch notice {
        case .pushed(let remote, let local): NoticeWords("Pushed \(remote) to origin", "from \(local) · upstream set")
        case .merged(let name, let target, _, _, _, _, _, _, _, _):
            NoticeWords("Merged \(name) into \(target)", notice.mergedText())
        case .failure(let title, let detail), .done(let title, let detail), .rolledBack(let title, let detail):
            NoticeWords(title, detail)
        case .keptAgentFiles(let title, let detail, _, _): NoticeWords(title, detail)
        case .deleted(let title, let detail, _, _, _): NoticeWords(title, detail)
        case .changedOnDisk(let path):
            NoticeWords("File changed on disk — diff refreshed", "nothing rolled back · \(path)")
        case .groupFinished(let report): words(of: report)
        case .mergeOffline(let machine):
            NoticeWords(ReviewWording.mergeOffline(machine), ReviewWording.mergeOfflineDetail(machine))
        }
    }

    private static func words(of report: GroupFinishReport) -> NoticeWords {
        var lines = report.reason.map { [$0 + "."] } ?? []
        lines += report.projects.map(\.line)
        if report.deleted {
            lines.append("Workspace deleted")
        } else if let kept = report.kept {
            lines.append("Workspace kept: \(kept)")
        }
        return NoticeWords(report.title, lines.joined(separator: "\n"))
    }
}

extension ReviewNotice {
    /// Returns `2 commits, 3 files · workspace deleted · synced files updated: 2` under "Merged … into main"; `nil`
    /// for another notice. `removedSince` says whether a removal that followed the merge still holds, for the history
    /// row that takes both in; `nil` tells what the merge itself did to the workspace.
    package func mergedText(removedSince: Bool? = nil) -> String? {
        guard case .merged(_, _, let commits, let files, let deleted, let stash, _, let agentFiles, let later, _) = self
        else { return nil }
        var detail = plural(commits, "commit", "commits") + ", " + plural(files, "file", "files")
        if removedSince ?? deleted { detail += " · workspace deleted" }
        if removedSince == nil, later { detail += " · deleted when \(AgentKind.defaultAgent.name)’s turn ends" }
        if let stash { detail += " · your changes stay in stash \(stash.prefix(7))" }
        if agentFiles > 0 { detail += " · synced files updated: \(agentFiles)" }
        return detail
    }
}
