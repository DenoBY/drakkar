#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Kind of an agent's background task other than a subagent, as its status names it.
package enum BackgroundTaskKind: Sendable, Hashable, Codable, CaseIterable {
    /// A command run in the background (`run_in_background`), a server or `tail -f` too.
    case shell
    case monitor
    case workflow
    /// A prompt the agent scheduled for itself in its session, such as a `/loop`: it wakes the agent when due.
    case cron
    /// A kind without a word of its own, such as an MCP task or a teammate.
    case other

    /// The word for one task of the kind: `shell`.
    package var noun: String {
        switch self {
        case .shell: "shell"
        case .monitor: "monitor"
        case .workflow: "workflow"
        case .cron: "cron"
        case .other: "task"
        }
    }
}

/// How many background tasks of each kind besides its subagents an agent still runs.
package struct BackgroundTaskCounts: Sendable, Hashable, Codable {
    package var shells = 0
    package var monitors = 0
    package var workflows = 0
    package var crons = 0
    package var others = 0

    package init(shells: Int = 0, monitors: Int = 0, workflows: Int = 0, crons: Int = 0, others: Int = 0) {
        self.shells = shells
        self.monitors = monitors
        self.workflows = workflows
        self.crons = crons
        self.others = others
    }

    /// Counts the tasks of `kinds`, one per element.
    package init(_ kinds: some Sequence<BackgroundTaskKind>) {
        for kind in kinds { self[kind] += 1 }
    }

    /// The count of tasks of `kind`.
    package subscript(kind: BackgroundTaskKind) -> Int {
        get {
            switch kind {
            case .shell: shells
            case .monitor: monitors
            case .workflow: workflows
            case .cron: crons
            case .other: others
            }
        }
        set {
            switch kind {
            case .shell: shells = newValue
            case .monitor: monitors = newValue
            case .workflow: workflows = newValue
            case .cron: crons = newValue
            case .other: others = newValue
            }
        }
    }

    /// All the tasks, of every kind.
    package var total: Int { shells + monitors + workflows + crons + others }

    /// True when no task of any kind runs.
    package var isEmpty: Bool { total == 0 }

    /// The kinds with a task, in the order the status names them.
    package var kinds: [BackgroundTaskKind] {
        BackgroundTaskKind.allCases.filter { self[$0] > 0 }
    }

    /// The counts of both.
    package static func + (lhs: Self, rhs: Self) -> Self {
        var sum = lhs
        for kind in BackgroundTaskKind.allCases { sum[kind] += rhs[kind] }
        return sum
    }
}
