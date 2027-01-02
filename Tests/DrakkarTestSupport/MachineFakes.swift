import DrakkarHost
import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import Foundation

package enum EngineFolders {
    private static let root: URL = {
        atexit { try? FileManager.default.removeItem(at: EngineFolders.root) }
        return FileManager.default.temporaryDirectory
            .appending(path: "drakkar-test-engines-\(UUID().uuidString)", directoryHint: .isDirectory)
    }()

    package static func fresh() -> URL {
        root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }
}

package struct NoProgramRunner: ProcessRunner {
    package init() {}

    package func run(_ request: ProcessRequest) async throws -> ProcessResult {
        throw ProcessError.executableNotFound(request.executable)
    }

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: ProcessError.executableNotFound(request.executable)) }
    }
}

package struct StayingDaemon: HostDaemonControl {
    package static let newerDaemon: Int32 = 7

    package init() {}

    package func isTakingOver(_ pid: Int32) async -> Bool { pid == Self.newerDaemon }
    package func handOver(to build: String) async throws(HostError) {}
    package func shutDown(endingSessions: Bool) async throws(HostError) {}
    package func exit() async {}
}

extension AutomationRunnerParts {
    package static func idle(in folder: URL = EngineFolders.fresh()) -> AutomationRunnerParts {
        AutomationRunnerParts(
            folder: folder,
            agents: [:],
            sessions: [],
            connections: NoAutomationConnections(),
            processes: NoProgramRunner(),
            loading: ClaudeFlowDialect(),
            hashing: { SHA256Digest.Hasher() },
            watcher: NoFolderWatcher(),
            trash: { _ in throw CocoaError(.featureUnsupported) },
            fold: { $0.lowercased() },
            banners: { _ in },
            leftBehind: MachineProcesses(table: UnknownProcessTable(), probes: [:]),
            allPIDs: { [] },
            resolveEnvironment: { [:] },
            appIsRunning: { false },
            program: "/usr/bin/false",
            log: DrakkarLog.silent
        )
    }
}

extension AskParts {
    package static var unanswered: AskParts { AskParts(agents: [:], environment: { [:] }) }
}

extension DeviceParts {
    package static var none: DeviceParts { DeviceParts(pairs: NoDevicePairs(), proxy: { nil }) }
}

extension FlowPluginSetup {
    package static var ofItsOwn: FlowPluginSetup {
        FlowPluginSetup(folder: EngineFolders.fresh())
    }
}

extension LanguageServerSetup {
    package static var ofTheTest: LanguageServerSetup {
        var setup = LanguageServerSetup.plain(environment: TestProcesses.environment)
        setup.cacheFolder = EngineFolders.fresh().path(percentEncoded: false)
        return setup
    }
}

extension GitAccess {
    package static func withoutKey() -> GitAccess {
        GitAccess(
            home: EngineFolders.fresh().path(percentEncoded: false),
            keyComment: "drakkar-host@test",
            runner: NoProgramRunner(),
            hostEnvironment: [:],
            log: DrakkarLog.silent
        )
    }
}

extension HostEngine {
    package static func userMacForTests(
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        languageServers: LanguageServerSetup = .ofTheTest,
        connections: any ConnectionsBook & ConnectionsBookEdits = MemoryConnectionsBook(),
        automations: AutomationRunnerParts = .idle(),
        ask: AskParts = .unanswered,
        flowPlugins: FlowPluginSetup = .ofItsOwn,
        flowFold: @escaping @Sendable (String) -> String = { $0.lowercased() },
        devices: DeviceParts = .none,
        keepAwake: KeepAwake = KeepAwake(enabled: false),
        seams: TestSeams = TestSeams()
    ) -> HostEngine {
        userMacForTests(
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home,
            parts: MacEngineParts(
                languageServers: languageServers,
                connections: connections,
                automations: automations,
                ask: ask,
                flowPlugins: flowPlugins,
                flowFold: flowFold,
                devices: devices
            ),
            keepAwake: keepAwake,
            seams: seams
        )
    }

    package static func serverForTests(
        identity: Identity,
        platform: any HostPlatform,
        storage: HostStorage,
        adapters: HostAgentAdapters,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        gitAccess: GitAccess = .withoutKey(),
        languageServers: LanguageServerSetup = .ofTheTest,
        connections: ConnectionStore = ConnectionStore(folder: nil, log: DrakkarLog.silent),
        automations: AutomationRunnerParts = .idle(),
        ask: AskParts = .unanswered,
        flowPlugins: FlowPluginSetup = .ofItsOwn,
        devices: DeviceParts = .none,
        refusesFolders: Bool = false,
        seams: TestSeams = TestSeams()
    ) -> HostEngine {
        serverForTests(
            identity: identity,
            platform: platform,
            storage: storage,
            adapters: adapters,
            home: home,
            parts: ServerEngineParts(
                gitAccess: gitAccess,
                languageServers: languageServers,
                connections: connections,
                automations: refusesFolders ? .folderRefused : .kept(automations),
                ask: ask,
                daemon: StayingDaemon(),
                flowPlugins: refusesFolders ? .folderRefused : .kept(flowPlugins),
                devices: refusesFolders ? .folderRefused : .kept(devices),
                configuration: FrameConnection.Configuration(),
                retireWait: HostEngine.retireWait
            ),
            seams: seams
        )
    }
}
