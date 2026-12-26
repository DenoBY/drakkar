import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// What Settings › Machines says of this Mac, as its host and its agents' programs tell it: what it is, its system,
/// this Drakkar's build and the agents its tabs start.
enum ThisMacFacts {
    private static let log = DrakkarLog(.machines)

    /// The row of this Mac in the machine list: `MacBook Pro · always on`; `Mac` while its host has not told.
    static func listLine(model: String?) -> String {
        "\(model ?? "Mac") · always on"
    }

    /// The panel's facts but its projects, which the window counts, and what this Mac is.
    ///
    /// - Parameters:
    ///   - programs: Finds the agents this Mac's tabs start.
    ///   - host: This Mac's host, which tells its system and what it is (`host.check`).
    /// - Returns: The facts, and what this Mac is, such as `MacBook Pro`.
    static func detail(_ programs: MacAgentPrograms, host: HostClient) async -> (detail: MachineDetail, model: String?)
    {
        var detail = MachineDetail()
        var machine: HostMachine?
        do {
            machine = try await host.call(.hostCheck, Empty()).machine
        } catch {
            log.error("This Mac's host did not tell its system", error: error)
        }
        detail.system = machine?.system
        detail.architecture = architecture
        detail.hostVersion = HostBuildName.app()
        detail.agents = await programs.found().mapValues { program in
            MachineAgentFacts(version: "\(program.version)", ownPath: shown(program.folder))
        }
        return (detail, machine?.model)
    }

    /// The architecture this build runs as: `arm64`, `x86_64`.
    private static var architecture: String {
        #if arch(arm64)
            "arm64"
        #else
            "x86_64"
        #endif
    }

    /// `folder` with `~` for the home folder: `~/.local/bin`.
    private static func shown(_ folder: URL) -> String {
        PathKey.tilde(folder, home: .homeDirectory)
    }
}
