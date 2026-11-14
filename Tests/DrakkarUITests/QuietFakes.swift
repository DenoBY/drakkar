import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

@testable import DrakkarUI

/// A release feed whose latest release is the oldest: no update is offered.
struct NoReleases: ReleaseFeed {
    func latest() async throws(ReleaseFeedError) -> Release {
        Release(version: "0.1.0", page: URL(filePath: "/"))
    }
}

/// A scan that finds no language servers.
struct NoLanguageServers: LanguageServerScanning {
    let userConfigPath = "/nowhere/lsp.json"
    func scan() async -> LanguageServerScan { LanguageServerScan(entries: [], found: [:], homeDirectory: "/") }
    func createUserConfigIfMissing() async throws {}
}

/// Settings of a machine card that do nothing.
@MainActor
final class QuietSetting: MachineSetting {
    func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String) {}
    func checkAgain() {}
    func install() {}
    func prepareSignIn(_ method: ClaudeSignInMethod?) {}
    func signIn(_ method: ClaudeSignInMethod, secret: String) {}
    func keepSync(instructions: Bool, connections: Bool) {}
    func checkAccess(_ hosting: String) {}
    func setIdentity(name: String, email: String) {}
    func addProject(_ name: String) {}
    func close() {}
}
