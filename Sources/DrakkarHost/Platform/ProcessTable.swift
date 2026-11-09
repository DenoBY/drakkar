import DrakkarModel

/// What the machine tells of its processes: which keep worktrees busy, and which an agent left running.
package protocol ProcessTable: Sendable {
    /// Returns every process of the machine with its parent, and the user's own with their working folders.
    func snapshot() -> ProcessSnapshot

    /// Returns every process of the machine.
    func allPIDs() -> [Int32]

    /// Returns the arguments `pid` was started with; `nil` when the process is gone or not the user's.
    func arguments(of pid: Int32) -> [String]?

    /// Returns the value of the variable `name` in the environment `pid` was started with, or that it is not set or
    /// the environment cannot be read.
    func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup

    /// Returns the user id the process runs as; `nil` when it is gone.
    func owner(of pid: Int32) -> UInt32?

    /// Returns the processes of the process group `group`; empty when they cannot be read.
    func members(ofGroup group: Int32) -> Set<Int32>
}

/// The processes of a machine at one moment.
package struct ProcessSnapshot: Sendable, Hashable {
    /// A process of the user with the folder it works in.
    package struct Process: Sendable, Hashable {
        package var pid: Int32
        /// The executable's file name, for a process whose arguments cannot be read.
        package var name: String
        /// Real path of the working directory, without a trailing slash.
        package var directory: String

        package init(pid: Int32, name: String, directory: String) {
            self.pid = pid
            self.name = name
            self.directory = directory
        }
    }

    /// The user's processes whose working folder could be read.
    package var processes: [Process]
    /// The parent of every process, any user's: a terminal's `login` between Drakkar and a shell is root's.
    package var parents: [Int32: Int32]

    package init(processes: [Process] = [], parents: [Int32: Int32] = [:]) {
        self.processes = processes
        self.parents = parents
    }
}

/// A machine that tells nothing of its processes: none keeps a worktree busy, none is found left running.
package struct UnknownProcessTable: ProcessTable {
    package init() {}

    package func snapshot() -> ProcessSnapshot { ProcessSnapshot() }

    package func allPIDs() -> [Int32] { [] }

    package func arguments(of pid: Int32) -> [String]? { nil }

    package func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup { .unreadable }

    package func owner(of pid: Int32) -> UInt32? { nil }

    package func members(ofGroup group: Int32) -> Set<Int32> { [] }
}
