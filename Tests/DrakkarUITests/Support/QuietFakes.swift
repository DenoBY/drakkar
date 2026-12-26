import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

@testable import DrakkarUI

/// An updater that never finds a newer version.
final class NoUpdates: AppUpdater {
    private(set) var onEvent: ((AppUpdaterEvent) -> Void)?
    func start(automatic: Bool, onEvent: @escaping (AppUpdaterEvent) -> Void) { self.onEvent = onEvent }
    func setAutomatic(_ automatic: Bool) {}
    func check() { onEvent?(.upToDate) }
    func choose(_ choice: UpdateChoice) {}
    func cancel() {}
    func restart() {}
    func restartRefused() {}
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
    func install(_ agents: [AgentKind]) {}
    func prepareSignIn(of agent: AgentKind, _ method: AgentSignInMethod?) {}
    func signIn(_ agent: AgentKind, _ method: AgentSignInMethod, secret: String) {}
    func keepSync(of agent: AgentKind, instructions: Bool, connections: Bool) {}
    func checkAccess(_ hosting: String) {}
    func setIdentity(name: String, email: String) {}
    func addProject(_ name: String) {}
    func close() {}
}

extension SettingsAppActions {
    /// The actions of a Settings window with no project window beside it; `playSound` hears the sounds.
    @MainActor
    static func quiet(playSound: @escaping (NotificationSound) -> Void = { _ in }) -> SettingsAppActions {
        SettingsAppActions(
            installInTerminal: { _ in nil },
            showInstallPane: {},
            playSound: playSound,
            remedy: { _, _ in }
        )
    }
}
