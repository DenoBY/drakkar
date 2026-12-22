import DrakkarCore
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarTestSupport
import Foundation

extension LocalHost {
    /// This Mac's host as the app builds it: the engine in this process on the macOS platform.
    ///
    /// - Parameters:
    ///   - processes: What the engine starts its programs with, git among them.
    ///   - trash: Where its git moves what a conflict's choice removes; by default nothing goes.
    ///   - automations: The automations whose files the engine serves, as the app's does; by default none.
    ///   - connections: The Mac's connections, as the app's engine has them; by default none.
    /// - Returns: The host, for an ``AppStore`` or a ``MachineStore``.
    static func inProcess(
        processes: any ProcessRunner = SystemProcessRunner(),
        trash: @escaping DarwinPlatform.Trash = { _ in throw CocoaError(.featureUnsupported) },
        automations: AutomationRunnerParts = .idle(),
        connections: any ConnectionsBook & ConnectionsBookEdits = MemoryConnectionsBook()
    ) -> LocalHost {
        let identity = HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test")
        let engine = HostEngine.userMacForTests(
            identity: identity,
            // Never the Mac's power state: the windows turn Keep awake on.
            platform: DarwinPlatform(processes: processes, trash: trash, sleepHold: NoSleepHold()),
            storage: .inMemory,
            adapters: HostAgentAdapters([
                ClaudeHostAdapter(
                    folders: ClaudeFolders(
                        root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID().uuidString)")
                    )
                )
            ]),
            connections: connections,
            automations: automations,
            flowFold: FlowSlug.folded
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
            sessions: AgentDefinitions.known.sessionVariables,
            connections: NoAutomationConnections(),
            processes: SystemProcessRunner(),
            loading: AgentDefinitions.known.flowLoadCommands,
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
            log: DrakkarLog.silent
        )
    }
}

/// A hold off sleep that holds nothing: the tests never touch the Mac's power state.
private struct NoSleepHold: SleepHold {
    func hold(reason: String) -> Bool { true }
    func release() {}
}
