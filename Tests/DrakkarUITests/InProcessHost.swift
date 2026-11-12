import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

extension LocalHost {
    /// This Mac's host as the app builds it: the engine in this process on the macOS platform.
    ///
    /// - Parameters:
    ///   - processes: What the engine starts its programs with, git among them.
    ///   - trash: Where its git moves what a conflict's choice removes; by default nothing goes.
    ///   - automations: The automations whose files the engine serves, as the app's does; `nil` for none.
    /// - Returns: The host, for an ``AppStore`` or a ``MachineStore``.
    static func inProcess(
        processes: any ProcessRunner = SystemProcessRunner(),
        trash: @escaping DarwinPlatform.Trash = { _ in throw CocoaError(.featureUnsupported) },
        automations: AutomationRunnerParts? = nil
    ) -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let engine = HostEngine(
            identity: identity,
            // Never the Mac's power state: the windows turn Keep awake on.
            platform: DarwinPlatform(processes: processes, trash: trash, sleepHold: NoSleepHold()),
            storage: .inMemory,
            claude: ClaudeFolders(
                root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
            ),
            agents: AgentAdapters.registry,
            automations: automations
        )
        return LocalHost(
            hostId: identity.hostId,
            build: identity.build,
            connect: { await engine.connectInMemory() }
        )
    }
}

extension AutomationRunnerParts {
    /// The automations of the data folder `folder` as this Mac's host serves the app's, with nothing that runs.
    ///
    /// - Parameters:
    ///   - folder: The data folder.
    ///   - trash: Where a deleted folder or Inbox item goes.
    /// - Returns: The parts, for the engine's `automations`.
    static func serving(_ folder: AppSupportFolder, trash: @escaping AutomationTrash) -> AutomationRunnerParts {
        AutomationRunnerParts(
            folder: folder.url,
            agents: [:],
            sessions: AgentAdapters.sessionVariables,
            connections: NoAutomationConnections(),
            processes: SystemProcessRunner(),
            loading: AgentAdapters.flowLoadCommands,
            hashing: DarwinPlatform.sha256,
            watcher: nil,
            trash: trash,
            fold: { FlowSlug.folded($0) },
            banners: { _ in },
            leftBehind: MachineProcesses(table: DarwinProcessTable()),
            allPIDs: { [] },
            resolveEnvironment: { [:] },
            appIsRunning: { true },
            schedulerIsAlive: { AutomationBackgroundLock.isHeld(folder) },
            program: "/usr/bin/false",
            log: SilentLog()
        )
    }
}

/// A hold off sleep that holds nothing: the tests never touch the Mac's power state.
private struct NoSleepHold: SleepHold {
    func hold(reason: String) -> Bool { true }
    func release() {}
}

/// Connections for automations that never run: none stands, none is reached.
private struct NoAutomationConnections: AutomationConnectionSource {
    func stands(_ automation: Automation) async -> Bool { false }
    func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {}
    func tools(of automation: Automation) async -> [AgentHeadlessTool] { AutomationInboxTools.always }
    func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal) -> [AgentMCPServer] {
        []
    }
    func turnedOff(for automation: Automation) async -> [String] {
        []
    }

    func scriptSecrets(of automation: Automation) async throws(AutomationConnectionRefusal) -> AutomationScriptSecrets?
    {
        nil
    }
    func sshNames(of automation: Automation) async -> [String] { [] }
    func writeSSHCommand(for names: [String], in folder: URL) throws {}
    func removeLeftovers(olderThan moment: Date) {}
}
