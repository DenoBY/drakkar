import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// What an agent's state tells: it needs the user, finished, failed, or created workspaces.
package struct AgentStateNotice: Sendable, Hashable {
    /// Why the user is told.
    package enum Kind: String, Sendable, Hashable {
        case needsYou
        case finished
        /// The agent's turn ended on an error (`StopFailure`), such as a server error.
        case failed
        /// The agent's turn ended at the usage limit of the user's subscription.
        case limit
        /// An agent created child workspaces while the user was not looking at its tab.
        case workspacesCreated

        /// Whether its tab counts in the Dock badge, whose switch says it counts the agents that need the user:
        /// those of the needs-you category, a question or the usage limit.
        package var countsInBadge: Bool {
            category == .needsYou
        }

        /// The switches in Settings that tell about it: an agent at the usage limit waits for the user, a failed
        /// turn is a finish too.
        package var category: NoticeCategory {
            switch self {
            case .needsYou, .limit: .needsYou
            case .finished, .failed: .finished
            case .workspacesCreated: .projectChanged
            }
        }
    }

    package var kind: Kind
    package var agent: AgentKind
    /// The project and tab, the title of the macOS banner.
    package var place: String
    /// What the agent asks, did or created.
    package var body: String
    /// What the agent asks, for a notice of an agent that needs the user.
    package var ask: AgentAsk?

    package init(kind: Kind, agent: AgentKind, place: String, body: String, ask: AgentAsk? = nil) {
        self.kind = kind
        self.agent = agent
        self.place = place
        self.body = body
        self.ask = ask
    }
}

/// A notice of a language server of the editor.
package enum LanguageServerNotice: Sendable, Hashable {
    /// The server is missing; `message` is its ``LanguageServerSpec/notInstalledMessage``, which may name
    /// the command that installs it.
    case notInstalled(name: String, message: String)
    /// The server stopped and stays stopped.
    case stopped(name: String, reason: String)
}

/// A notice with no data of its own beyond its words.
package struct NoticeMessage: Sendable, Hashable {
    /// The mark in front of the title.
    package enum Tone: Sendable, Hashable {
        case done
        case waiting
        case error
        /// Work that goes on.
        case working
        /// An agent's turn ended at the usage limit: grey.
        case limit
        /// Work the user stopped, such as Cancel of a background activity: grey.
        case stopped
    }

    package var tone: Tone
    package var title: String
    package var detail: String?
    /// Red lines under the text, such as what git refused, a line each.
    package var alert: String?

    package init(_ tone: Tone, title: String, detail: String? = nil, alert: String? = nil) {
        self.tone = tone
        self.title = title
        self.detail = detail
        self.alert = alert
    }
}

/// Several changes of one agent's tab folded into one notice: `claude made changes ×6`.
package struct NoticeBurst: Sendable, Hashable {
    /// The notices folded in, oldest first; each goes to the history as its own row.
    package var members: [Notice]
}

/// What a notice tells, kind by kind, with the data its actions need.
///
/// It holds values only: ``NoticeWords`` says them, the UI gives them a look and runs their actions.
package enum NoticeContent: Sendable, Hashable {
    /// An agent needs the user, finished, failed, or created workspaces.
    case agent(AgentStateNotice)
    /// An agent's changes of one kind to the backlog; joins add their tasks.
    case backlog(BacklogNotice)
    /// An agent's changes to the flows, oldest first; Allow notices are never joined, so they hold one.
    case flow([FlowNotice])
    /// A notice about a project's workspace settings.
    case workspace(WorkspaceNotice)
    /// The teardown the trash purge ran for a deleted workspace.
    case teardown(TeardownNotice)
    /// A shared line changed on several machines while they were out of touch: the user chooses whose version stays.
    case sharedFiles(SharedFilesConflict)
    /// The hook server lost its port, listens again, or agents lost Drakkar's tools.
    case hookServer(HookServerNotice.Kind)
    /// An outcome of a project's work that has no place of its own.
    case project(ProjectNotice)
    /// An outcome of Review: a push, a merge, a delete.
    case review(ReviewNotice)
    /// A carry of a workspace's agent files that wrote something or left a conflict.
    case agentFilesCarry(AgentFilesCarryNotice)
    /// A message of Welcome, such as a folder that is gone.
    case welcome(String)
    /// A newer Drakkar is downloaded or found, or its background download failed.
    case update(UpdateNotice)
    /// The outcome of a git action in one repository.
    case gitAction(GitActionReport)
    /// The outcome of a git action across the projects of a folder of several repositories.
    case projectsReport(ProjectsReport)
    /// Branches deleted from the Git log.
    case branchesDeleted(BranchDeletionResult)
    /// An Undo of deleted branches that git partly refused.
    case branchesRestored(BranchRestoreResult)
    /// A renamed local branch, and what origin took of the rename.
    case branchRenamed(BranchRenameResult)
    /// Text went to the pasteboard; a later copy replaces it.
    case copied(title: String, detail: String)
    /// A program in a terminal asked for a notification (OSC 9 or 777).
    case terminal(title: String, body: String)
    /// A command of a shell tab out of sight ended after a long run.
    case command(FinishedCommand)
    /// A workspace's setup failed.
    case setupFailed(SetupFailedNotice)
    /// A language server is missing or stopped.
    case languageServer(LanguageServerNotice)
    /// The user deleted something on Settings › Flows; Undo brings it back.
    case flowDeleted(FlowDeletion)
    /// A project's excluded folders changed by the user; Undo puts them back.
    case excludedFolders(ExcludedFolderUndo)
    /// A project's place taken from a server into its Trash; Undo brings it back while the server keeps it.
    case placeRemoved(RemovedPlace)
    /// A project's row taken off the list, by Remove from list or for the Trash; Undo puts it back.
    case projectRemoved(RemovedProject)
    /// The purge of a project moved to the Trash stopped on something that stayed: what and where, with Show in Finder
    /// on this Mac.
    case purgeLeftover(ProjectPurgeLeftover)
    /// The user deleted tasks in Backlog, one after another in the order of the items; Undo puts them back in the
    /// reverse order, as each index counts the tasks left by the deletes before it.
    case tasksDeleted([BacklogNotice.Item])
    /// Words only, such as `File not found` or `Updating 3 projects…`.
    case message(NoticeMessage)
    /// Automations, connections and the Inbox.
    case automation(AutomationNotice)
    /// Changes of one agent's tab folded into one notice.
    case burst(NoticeBurst)
    /// News of a machine: a workspace moved there, its host restarted, its Claude sign-in, a concern there, what the
    /// servers did while this Mac was away.
    case machine(MachineNotice)

    /// True when leaving without a reaction makes the notice missed: it has an action, or it is an agent's
    /// state or a terminal's notification.
    package var awaitsReaction: Bool {
        switch self {
        case .agent, .backlog, .flow, .workspace, .terminal, .command, .setupFailed, .flowDeleted, .placeRemoved,
            .projectRemoved, .purgeLeftover, .tasksDeleted, .burst, .sharedFiles:
            true
        // The answer to the user's own click: its Undo is there for a moment, as Copied is.
        case .excludedFolders:
            false
        // A downloaded update installs on quit anyway, and Check for Updates… finds one again: nothing is missed.
        case .update:
            false
        case .teardown(let notice):
            switch notice.kind {
            case .failed: true
            case .erased, .leftover: false
            }
        case .hookServer(let kind): kind.isLost
        case .project(let notice):
            switch notice {
            // A failure with no place of its own, such as a stash a merge left, is told only here.
            case .gitInitialized, .removedMerged, .removedCopies, .failure, .failureNamingProject,
                .operationStopped:
                true
            // The button that failed is the retry, right where the user is.
            case .done, .fetchFailed: false
            case .fileRename(let outcome): outcome.tone == .error
            // Show on <machine> only goes where the user just sent the files: a send that went is not missed.
            case .filesSent(let notice): notice.tone == .error
            case .ignoreAdded: false
            }
        case .review(let notice): Self.awaitsReaction(notice)
        case .agentFilesCarry(let carry): !carry.carry.conflicts.isEmpty
        case .gitAction(let report): report.showsCommits || report.keptStash != nil
        case .projectsReport(let report): report.lines.contains { $0.outcome != .unchanged }
        case .branchesDeleted(let result): result.undo != nil
        case .branchRenamed(let result): result.retry != nil
        case .welcome, .branchesRestored, .copied, .message, .languageServer: false
        case .automation(let notice): notice.awaitsReaction
        // The bell's row of a concern stands for it until the concern is gone, its row of the summary until the
        // history is opened.
        case .machine(let notice):
            switch notice {
            case .attention, .away, .backOnline: false
            case .moved, .restarted, .signInExpired, .linkLost, .updateFailed, .workspaceLost: true
            }
        }
    }

    private static func awaitsReaction(_ notice: ReviewNotice) -> Bool {
        switch notice {
        case .merged, .keptAgentFiles: true
        case .deleted(_, _, let teardownFailed, _, let undo): teardownFailed || undo != nil
        case .groupFinished(let report): !report.succeeded || report.undo != nil
        case .pushed, .failure, .done, .rolledBack, .changedOnDisk, .mergeOffline: false
        }
    }

    /// The lifetime a notice of this kind gets unless its poster says otherwise: a confirmation of the user's
    /// own quick action, as Copied or a rolled-back hunk, goes sooner.
    var defaultLifetime: NoticeLifetime {
        switch self {
        case .copied, .review(.rolledBack), .placeRemoved, .excludedFolders: .reply
        case .project(.fileRename(let outcome)): outcome.lifetime
        case .project(.filesSent(let notice)): notice.lifetime
        case .project(.ignoreAdded): .reply
        default: .standard
        }
    }

    /// What joins notices of one source: a later one of the same kind adds to the one in the stack;
    /// `nil` for a notice that never joins.
    var joinKind: String? {
        switch self {
        case .agent(let notice): notice.kind == .workspacesCreated ? "agent.workspacesCreated" : nil
        case .backlog(let notice): "backlog.\(notice.change)"
        case .flow(let notices):
            joinsBurst ? notices.last.map { "flow.\($0.title)" } : nil
        case .terminal: "terminal"
        case .sharedFiles(let conflict): conflict.id
        case .gitAction(let report): report.keptStash == nil ? "git.\(report.title)" : nil
        case .message(let message): "message.\(message.title)"
        case .project(.fetchFailed): "project.fetchFailed"
        case .automation(.changed(let automation, _)): "automation.changed.\(automation)"
        default: nil
        }
    }

    /// True when a repeat that goes straight to the history, in the background or with the stack off, joins
    /// the row of the last one instead of a row, banner and sound of its own: a program in a terminal can
    /// notify in a loop.
    var joinsInHistory: Bool {
        if case .terminal = self { true } else { false }
    }

    /// What a later notice of the same thing replaces instead of joining, with no ×N; `nil` for none.
    var replacement: NoticeReplacement? {
        switch self {
        case .agent(let notice):
            notice.kind == .workspacesCreated ? nil : .ofSource("agent.state")
        case .copied: .anywhere("copied")
        case .teardown(let notice): .anywhere("teardown:\(notice.entry.recordFile.path(percentEncoded: false))")
        case .workspace(let notice): .anywhere("workspace-settings:\(PathKey.normalized(notice.project))")
        case .setupFailed(let notice): .anywhere("setup-failed:\(PathKey.normalized(notice.path))")
        case .machine(.linkLost(let machine, _)), .machine(.backOnline(let machine)):
            .anywhere("server-link:\(machine)")
        default: nil
        }
    }

    /// True when it can fold into a burst of its source's changes.
    var joinsBurst: Bool {
        switch self {
        case .backlog: true
        case .flow(let notices): notices.last.map { !$0.awaitsAllow && !$0.isProblem } ?? false
        case .workspace(let notice):
            if case .agentSaved = notice.kind { true } else { false }
        default: false
        }
    }

    /// True when opening the source tab takes it off the stack, as an agent's state.
    var goesWhenTabSeen: Bool {
        switch self {
        case .agent, .terminal, .command, .setupFailed: true
        case .backlog(let notice): notice.change != .deleted
        default: false
        }
    }

    /// True for the Undo of a backlog delete, which outlives a look at the tab and its missed mark.
    var isBacklogDeletion: Bool {
        switch self {
        case .backlog(let notice): notice.change == .deleted
        case .tasksDeleted: true
        case .burst(let burst): burst.members.contains { $0.content.isBacklogDeletion }
        default: false
        }
    }

    /// The flow line a flow notice tells of, whose older notices lose Allow; `nil` for others and for a
    /// follow-up about a failed Allow or Undo.
    var flowLine: FlowLineKey? {
        guard case .flow(let notices) = self, let last = notices.last, !last.isProblem, let line = last.line else {
            return nil
        }
        return FlowLineKey(flow: last.flow, line: line)
    }

    /// True when it still offers Allow for the text of `line`.
    func offersAllow(of line: FlowLineKey) -> Bool {
        guard case .flow(let notices) = self else { return false }
        return notices.contains { $0.awaitsAllow && $0.flow == line.flow && $0.line == line.line }
    }

    /// The same notice without Allow: the line no longer has the text it shows.
    func withoutAllow() -> NoticeContent {
        guard case .flow(var notices) = self else { return self }
        for index in notices.indices { notices[index].allowing = nil }
        return .flow(notices)
    }

    /// How many events it counts for in ×N: the tasks of a backlog change, one for the rest.
    var weight: Int {
        switch self {
        case .backlog(let notice): max(notice.items.count, 1)
        case .flow(let notices): max(notices.count, 1)
        case .burst(let burst): burst.members.reduce(0) { $0 + $1.count }
        default: 1
        }
    }

    /// This notice with a later one of the same kind joined in: backlog tasks and flow changes add up, the
    /// rest takes the later words.
    func joining(_ later: NoticeContent) -> NoticeContent {
        switch (self, later) {
        case (.backlog(var notice), .backlog(let next)):
            notice.items += next.items
            notice.changedAt = next.changedAt
            return .backlog(notice)
        case (.flow(let notices), .flow(let next)):
            return .flow(notices + next)
        default:
            return later
        }
    }
}

/// A line of a flow, by the flow's slug and the line's id.
struct FlowLineKey: Hashable {
    var flow: String
    var line: String
}

/// Which earlier notice a new one replaces.
enum NoticeReplacement: Hashable {
    /// The earlier one of the same source with this key, such as an agent's previous state in its tab.
    case ofSource(String)
    /// The earlier one with this key from any source, such as the previous Copied.
    case anywhere(String)
}
