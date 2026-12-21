import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What a notice says, written once: the card of a window and the macOS banner both take it from here.
package struct NoticeWords: Sendable, Hashable {
    package var title: String
    package var code: String?
    package var text: String?
    package var alert: String?
    /// Who made the change and where, for a banner: a card draws the agent's mark and names the place in its own
    /// line.
    package var author: String?

    package init(_ title: String, _ text: String? = nil, code: String? = nil, alert: String? = nil) {
        self.title = title
        self.text = text
        self.code = code
        self.alert = alert
    }

    init(_ words: (title: String, detail: String?)) {
        self.init(words.title, words.detail)
    }

    var bannerDetail: String? {
        let told = [code, text].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " ")
        let lines = [told, author, alert].compactMap(\.self).filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

extension NoticeSource {
    package var changesAgent: AgentKind {
        agent ?? .defaultAgent
    }
}

extension Notice {
    package var words: NoticeWords {
        content.words(from: source)
    }
}

extension NoticeContent {
    // swiftlint:disable:next cyclomatic_complexity
    package func words(from source: NoticeSource) -> NoticeWords {
        switch self {
        case .agent(let state): Self.words(of: state)
        case .backlog(let notice): NoticeWords(notice.change.words(plural: notice.items.count > 1), notice.titles)
        case .flow(let notices): Self.words(of: notices)
        case .workspace(let notice): Self.words(of: notice)
        case .teardown(let notice): NoticeWords(notice.title, notice.detail)
        case .sharedFiles(let conflict): NoticeWords(conflict.title, conflict.detail)
        case .hookServer(let kind): Self.words(of: kind)
        case .project(let notice): Self.words(of: notice, in: source.projectName)
        case .review(let notice): Self.words(of: notice)
        case .agentFilesCarry(let shown): Self.words(of: shown)
        case .welcome(let message): NoticeWords(message, "Remove it from the list or open its new place")
        case .update(let update): NoticeWords(update.title, update.detail)
        case .gitAction(let report): NoticeWords(report.title, report.detail.isEmpty ? nil : report.detail)
        case .projectsReport(let report): Self.words(of: report)
        // The card of a deletion and of its failed Undo says more, in the words of the Git log's own report, which
        // the UI keeps.
        case .branchesDeleted(let result): NoticeWords("Deleted " + plural(result.deleted.count, "branch", "branches"))
        case .branchesRestored(let result):
            NoticeWords("Branches not all restored", alert: result.failureLines.joined(separator: "\n"))
        case .branchRenamed(let result): NoticeWords(result.title, result.detail, alert: result.alert)
        case .copied(let title, let detail): NoticeWords(title, detail)
        case .terminal(let title, let body): NoticeWords(title, body)
        case .command(let command): NoticeWords(command.title, alert: command.alert)
        case .setupFailed(let failed): Self.words(of: failed)
        case .languageServer(let server): Self.words(of: server)
        case .flowDeleted(let deletion): NoticeWords(deletion.title, deletion.detail)
        case .excludedFolders(let undo): NoticeWords(undo.title)
        case .placeRemoved(let removed): NoticeWords(removed.title)
        case .projectRemoved(let removed): NoticeWords(removed.title, removed.detail.isEmpty ? nil : removed.detail)
        case .purgeLeftover(let leftover): NoticeWords(leftover.title, leftover.detail)
        case .tasksDeleted(let items):
            NoticeWords(
                BacklogNotice.Change.deleted.words(counting: items.count),
                items.map(\.task.title).joined(separator: ", ")
            )
        case .message(let message): NoticeWords(message.title, message.detail, alert: message.alert)
        case .automation(let notice): NoticeWords(notice.words)
        case .machine(let notice): NoticeWords(notice.words)
        case .burst(let burst): Self.words(of: burst, by: source.changesAgent)
        }
    }

    private static func words(of state: AgentStateNotice) -> NoticeWords {
        let name = state.agent.name
        // The body is `Failed · server error`, `Usage limit · resets at 20:20`, `claude created 3 workspaces · a, b`:
        // the title says its first part in the notice's own words, the text the rest.
        let parts = state.body.split(separator: " · ", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : nil
        switch state.kind {
        case .needsYou:
            guard let ask = state.ask else { return NoticeWords("\(name) needs you", state.body) }
            let verb = ask.verb.rawValue
            return NoticeWords("\(name) \(verb.prefix(1).lowercased() + verb.dropFirst())", ask.summary)
        case .finished: return NoticeWords("\(name) finished")
        case .failed: return NoticeWords("\(name) failed", rest)
        case .limit: return NoticeWords("\(name) hit the usage limit", rest)
        case .workspacesCreated: return NoticeWords(parts.first ?? state.body, rest)
        }
    }

    private static func words(of notices: [FlowNotice]) -> NoticeWords {
        guard let last = notices.last else { return NoticeWords("") }
        // A follow-up's detail says what to do; a change's says who made it and where.
        var words = NoticeWords(last.title, last.isProblem ? last.detail : nil)
        if !last.isProblem { words.author = last.detail }
        return words
    }

    private static func words(of notice: WorkspaceNotice) -> NoticeWords {
        if case .notSetUp(let notCopied) = notice.kind, !notCopied.isEmpty {
            return NoticeWords(notice.title, "Not copied: \(notCopied.listed)")
        }
        return NoticeWords(notice.title, notice.detail)
    }

    private static func words(of kind: HookServerNotice.Kind) -> NoticeWords {
        switch kind {
        case .lost(let agent):
            return NoticeWords(
                "Drakkar lost touch with \(agent?.name ?? "agents")",
                "The hook server stopped; statuses and flow checks pause."
            )
        case .listeningAgain:
            return NoticeWords(
                "Listening again",
                "Agents started earlier still use the old address: restart them to see their status."
            )
        case .toolsUnreachable(let agent, let version):
            let program = version.map { "\(agent.productName) \($0)" } ?? "This \(agent.productName)"
            return NoticeWords(
                "\(agent.name) can’t use Drakkar’s tools",
                "\(program) stopped filling in Drakkar’s settings for its tools. "
                    + "Agents can’t create or merge workspaces until Drakkar is updated."
            )
        }
    }

    private static func words(of shown: AgentFilesCarryNotice) -> NoticeWords {
        let lines = shown.carry.conflicts.map { AgentFileWording.notCarriedLine($0, base: shown.baseName) }
        return NoticeWords(
            AgentFileWording.carryTitle(shown),
            AgentFileWording.carried(shown),
            alert: lines.isEmpty ? nil : lines.joined(separator: "\n")
        )
    }

    private static func words(of report: ProjectsReport) -> NoticeWords {
        let done = report.doneLines.map(\.shown)
        let failed = report.failedLines.map(\.shown)
        return NoticeWords(
            report.title,
            done.isEmpty ? nil : done.joined(separator: "\n"),
            alert: failed.isEmpty ? nil : failed.joined(separator: "\n")
        )
    }

    private static func words(of failed: SetupFailedNotice) -> NoticeWords {
        failed.command.isEmpty
            ? NoticeWords(failed.title, failed.detail, alert: failed.error)
            : NoticeWords(failed.title, failed.outcome, code: failed.command, alert: failed.error)
    }

    private static func words(of server: LanguageServerNotice) -> NoticeWords {
        switch server {
        case .stopped(let name, let reason): return NoticeWords("\(name) stopped", reason)
        case .notInstalled(let name, let message):
            let title = "\(name) is not installed"
            guard let install = LanguageServerInstall(notInstalledMessage: message) else { return NoticeWords(title) }
            return NoticeWords(
                title,
                install == .xcode
                    ? "It ships with Xcode. Install the command line tools with \(install.instruction)"
                    : "Install it with \(install.instruction)"
            )
        }
    }

    private static func words(of burst: NoticeBurst, by agent: AgentKind) -> NoticeWords {
        let kinds = burst.members.map { member in
            let words: String =
                switch member.content {
                case .backlog(let changes): changes.change.words(plural: member.count > 1)
                default: member.words.title
                }
            return member.count > 1 ? "\(words) ×\(member.count)" : words
        }
        return NoticeWords("\(agent.name) made changes", kinds.joined(separator: " · "))
    }
}
