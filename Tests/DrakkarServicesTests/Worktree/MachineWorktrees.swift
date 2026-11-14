import Darwin
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation

@testable import DrakkarHost

extension ClaudeCopyProbe {
    /// Claude's probe on this Mac, reading the session registry of `home`, by default a folder that is not there.
    static func onThisMac(
        home: ClaudeFolders = ClaudeFolders(root: URL(filePath: "/nonexistent-claude", directoryHint: .isDirectory)),
        isAlive: @escaping @Sendable (Int32) -> Bool = MachineProcesses.isAlive
    ) -> ClaudeCopyProbe {
        let platform = DarwinPlatform(processes: TempRepository.appRunner)
        return ClaudeCopyProbe(home: home, processStart: { platform.processStart(of: $0) }, isAlive: isAlive)
    }
}

extension MachineProcesses {
    /// The processes of this Mac with Claude's probe of its locks; `ownPID` stands for Drakkar's.
    static func onThisMac(
        ownPID: Int32 = getpid(),
        grace: Duration = .seconds(3),
        table: any ProcessTable = DarwinProcessTable()
    ) -> MachineProcesses {
        MachineProcesses(table: table, probes: [.claude: ClaudeCopyProbe.onThisMac()], ownPID: ownPID, grace: grace)
    }
}
