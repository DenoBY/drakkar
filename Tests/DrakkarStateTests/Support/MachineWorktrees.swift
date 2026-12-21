import Darwin
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import Foundation

extension MachineProcesses {
    /// The processes of this Mac, with Claude's probe of its locks reading the session registry of `claude`.
    static func onThisMac(claude: ClaudeFolders = ClaudeFolders(root: URL(filePath: "/nonexistent-claude")))
        -> MachineProcesses
    {
        MachineProcesses(table: DarwinProcessTable(), probes: [.claude: ClaudeCopyProbe.onThisMac(claude: claude)])
    }
}

extension DiskWorktreeInventory {
    /// The inventory of this Mac's repositories through `git`, reading the session registry of `claude`.
    static func onThisMac(git: any GitClient, claude: ClaudeFolders, home: URL) -> DiskWorktreeInventory {
        DiskWorktreeInventory(
            git: git,
            agents: AgentDefinitions.known.registry,
            probes: [.claude: ClaudeCopyProbe.onThisMac(claude: claude)],
            home: home,
            creationDate: FileCreationDate.of,
            log: DrakkarLog.silent
        )
    }
}

extension ClaudeCopyProbe {
    /// Claude's probe on this Mac, reading the session registry of `claude`.
    static func onThisMac(claude: ClaudeFolders) -> ClaudeCopyProbe {
        let platform = DarwinPlatform(processes: SystemProcessRunner())
        return ClaudeCopyProbe(home: ClaudeFolders(root: claude.root), processStart: { platform.processStart(of: $0) })
    }
}
