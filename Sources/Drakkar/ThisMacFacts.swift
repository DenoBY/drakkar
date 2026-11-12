import DrakkarProtocol
import DrakkarRemote
import DrakkarServices
import DrakkarUI
import Foundation
import os

/// What Settings › Machines says of this Mac, as its host and the user's shell tell it: what it is, its system, this
/// Drakkar's build and the user's own claude.
enum ThisMacFacts {
    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// The row of this Mac in the machine list: `MacBook Pro · always on`; `Mac` while its host has not told.
    static func listLine(model: String?) -> String {
        "\(model ?? "Mac") · always on"
    }

    /// The panel's facts but its projects, which the window counts, and what this Mac is.
    ///
    /// - Parameters:
    ///   - facts: Finds the claude the user's shell runs.
    ///   - host: This Mac's host, which tells its system and what it is (`host.check`).
    /// - Returns: The facts, and what this Mac is, such as `MacBook Pro`.
    static func detail(_ facts: MacSetupFacts, host: HostClient) async -> (detail: MachineDetail, model: String?) {
        var detail = MachineDetail()
        var machine: HostMachine?
        do {
            machine = try await host.call(.hostCheck, Empty()).machine
        } catch {
            log.error("This Mac's host did not tell its system: \(String(describing: error), privacy: .private)")
        }
        detail.system = machine?.system
        detail.architecture = architecture
        detail.hostVersion = HostBuildName.app()
        if let claude = await facts.claude() {
            detail.claude = ClaudeFacts(version: "\(claude.version)", ownPath: shown(claude.folder))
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
        var path = folder.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        var home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
