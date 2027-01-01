import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How the setup of a workspace goes or ended, for a client that shows no window of its machine.
///
/// It names no command, environment, output or path: a device hears it.
package struct WorkspaceSetup: Codable, Hashable, Sendable {
    package struct State: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// The worktree is there, its files are being copied.
        package static let preparing = State(rawValue: "preparing")
        /// "Run this setup?" waits for the user on the Mac.
        package static let waitsForApproval = State(rawValue: "waitsForApproval")
        package static let running = State(rawValue: "running")
        package static let succeeded = State(rawValue: "succeeded")
        package static let failed = State(rawValue: "failed")
        /// The user stopped it, or Drakkar was closed while it ran.
        package static let stopped = State(rawValue: "stopped")
        /// The user did not allow it: the agent goes on without.
        package static let skipped = State(rawValue: "skipped")
    }

    /// The agent the workspace was made for, while it has not started.
    package struct AwaitedAgent: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// It starts by itself once the setup lets it.
        package static let comes = AwaitedAgent(rawValue: "comes")
        /// It starts, with its task, only when the user runs the setup again or starts it without.
        package static let held = AwaitedAgent(rawValue: "held")
    }

    package struct Action: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let runAgain = Action(rawValue: "runAgain")
        /// Starts the agent held in the folder as it is.
        package static let startAgent = Action(rawValue: "startAgent")
        package static let stop = Action(rawValue: "stop")
    }

    package var state: State
    /// A sentence, when there is more to say than the state does.
    package var reason: String?
    /// The projects of a workspace of several repositories whose setup failed or was stopped.
    package var projects: [String]?
    /// `nil` once no agent waits: it started, or none was to start.
    package var agent: AwaitedAgent?
    /// What a client may ask with ``ProjectsCall/actOnSetup(_:_:)`` now.
    package var actions: [Action]

    package init(
        _ state: State,
        reason: String? = nil,
        projects: [String]? = nil,
        agent: AwaitedAgent? = nil,
        actions: [Action] = []
    ) {
        self.state = state
        self.reason = reason
        self.projects = projects
        self.agent = agent
        self.actions = actions
    }

    package init(endedWith result: WorkspaceCommandRun.Result, projects: [String]? = nil, holdsAgent: Bool) {
        let state: State =
            switch result {
            case .succeeded: .succeeded
            case .failed, .couldNotStart, .keptChanges: .failed
            case .cancelled: .stopped
            case .notApproved: .skipped
            }
        let isHeld = holdsAgent && result.holdsAgent
        self.init(
            state,
            reason: Self.reason(of: result),
            projects: projects,
            agent: isHeld ? .held : nil,
            actions: isHeld ? [.runAgain, .startAgent] : []
        )
    }

    package static func cutShort(holdsAgent: Bool) -> Self {
        var setup = Self(endedWith: .cancelled, holdsAgent: holdsAgent)
        setup.reason = WorkspaceCommandRun.cutShort
        return setup
    }

    package init(failures: [(project: String, result: WorkspaceCommandRun.Result)], holdsAgent: Bool) {
        let worst = failures.first { $0.result != .cancelled } ?? failures.first
        self.init(
            endedWith: worst?.result ?? .cancelled,
            projects: failures.map(\.project),
            holdsAgent: holdsAgent
        )
        let mayHaveSeveralReasons = failures.count > 1
        if mayHaveSeveralReasons { reason = nil }
    }

    private static func reason(of result: WorkspaceCommandRun.Result) -> String? {
        switch result {
        case .failed(let status): "It exited with code \(status)."
        case .couldNotStart: "It did not start."
        case .keptChanges: "Its files were changed in this workspace and are not committed."
        case .succeeded, .cancelled, .notApproved: nil
        }
    }
}

extension HostError.RefusalReason {
    package static let setupMovedOn = HostError.RefusalReason(rawValue: "setupMovedOn")
}

/// An entry of the topic `setups`; `id` is ``ProjectWorkspace/id``.
package struct SetupOfWorkspace: Codable, Hashable, Sendable, Identifiable {
    package var project: ProjectID
    package var id: UUID
    package var setup: WorkspaceSetup

    package var address: WorkspaceAddress { .workspace(project: project, id: id) }

    package init(project: ProjectID, id: UUID, setup: WorkspaceSetup) {
        self.project = project
        self.id = id
        self.setup = setup
    }
}

package struct ToldSetup: Codable, Hashable, Sendable {
    package var project: ProjectID
    package var folder: URL
    /// `nil` where only the marker in the folder names the workspace yet.
    package var id: UUID?
    package var setup: WorkspaceSetup

    package init(project: ProjectID, folder: URL, id: UUID?, setup: WorkspaceSetup) {
        self.project = project
        self.folder = folder
        self.id = id
        self.setup = setup
    }
}
