import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

#if os(Linux)
    @testable import DrakkarHostLinux
#endif

/// Every kind of the host's data files against the files released Drakkars wrote, `Fixtures/DataFiles/v<X.Y.Z>/`:
/// the current version reads and is written back as it was, a newer one is left alone, an older one is upgraded once or
/// set aside.
@Suite("Host data files: the samples of released versions")
struct HostDataFileSamplesTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/DataFiles", directoryHint: .isDirectory)

    private static let project = "/Users/me/code/shop"

    private static func some<Value>(_ value: Value?) throws -> Value {
        try #require(value)
    }

    private static func claudeFolders(in folder: URL) -> ClaudeSetupFolders {
        ClaudeSetupFolders(
            AgentSetupFolders(
                root: folder.appending(path: "claude"),
                secrets: folder.appending(path: "secrets"),
                home: folder.path(percentEncoded: false),
                machine: "m"
            )
        )
    }

    private static func state<Content: StateFileContent>(_ type: Content.Type, _ name: String, in folder: URL) throws
        -> VersionedFile<Content>
    {
        try some(StateFiles(folder: folder, log: .silent).file(type, named: name))
    }

    private static let automationStateSamples: [DataFileSamples] = [
        .of("automation-enabled.json") { AutomationPlaces(folder: $0).ticks.stored }.excusing(.snakeOrIdKeys),
        .of("automation-approvals.json") { AutomationPlaces(folder: $0).approvals.stored },
        .of("automation-schedule.json") { AutomationPlaces(folder: $0).schedule.stored }.excusing(.snakeOrIdKeys),
        .of("automation-mode.json") { AutomationPlaces(folder: $0).mode.stored },
        .of("automation-change-notices.json") { AutomationPlaces(folder: $0).changeNotices.stored },
        .of("automation-app-change-notices.json") { AutomationPlaces(folder: $0).appChangeNotices.stored },
        .of("automation-change-requests.json") {
            AutomationPlaces(folder: $0).changeRequests.file
        }.excusing(.snakeOrIdKeys, .secondsSince2001),
        .of("automation-trashed.json") { AutomationPlaces(folder: $0).trashed.stored },
        .of("automation-sessions--idle-end.json") {
            try state(IdleEndRecord.self, AutomationSessions.idleEndFile, in: $0)
        },
    ]

    private static let automationRecordsSamples: [DataFileSamples] = [
        .of("automation-requests--request.json", bytes: .anyKeyOrder) { folder in
            let file = AutomationPlaces(folder: folder).requests.appending(
                path: "\(UUID().uuidString.lowercased()).json"
            )
            return AutomationRequestFolder(folder: folder).stored(file)
        },
        .of("automation-run-files--start.json") { folder -> VersionedFile<AutomationRunContext> in
            AutomationRecordFile.at(
                AutomationPlaces(folder: folder).runStart(of: UUID()),
                versions: AutomationRunStart.Versions.self,
                coding: runFileCoding
            )
        }.excusing(.snakeOrIdKeys, .secondsSince2001),
        .of("automation-run-notices--run.json") { folder -> VersionedFile<AutomationRunNotices> in
            AutomationRecordFile.at(
                AutomationPlaces(folder: folder).runNotices(of: UUID()),
                versions: AutomationRunNotices.Versions.self,
                coding: runFileCoding
            )
        },
        .of("automation-runs--run.json") { folder -> VersionedFile<AutomationRun> in
            AutomationRecordFile.at(
                AutomationPlaces(folder: folder).runs.appending(path: "a/r/\(AutomationRun.fileName)"),
                versions: AutomationRunStore.RunVersions.self
            )
        }.excusing(.snakeOrIdKeys),
        .of("inbox--item.json") { folder -> VersionedFile<InboxItem> in
            AutomationRecordFile.at(
                AutomationPlaces(folder: folder).inbox.appending(path: "\(UUID().uuidString.lowercased()).json"),
                versions: InboxFolder.ItemVersions.self
            )
        }.excusing(.snakeOrIdKeys),
    ]

    private static let claudeSamples: [DataFileSamples] = [
        .of("session-index.json", bytes: .anyKeyOrder) {
            SessionIndexFile(url: $0.appending(path: "session-index.json"), build: "0.4.0 (812)").stored
        }.excusing(.secondsSince2001),
        .of("moves--sessions.json", bytes: .anyKeyOrder) {
            SessionMover.storedRecord(of: UUID(), in: MoveFolders(root: $0))
        },
        .of("claude-token.json") { ClaudeAuth.storedToken(in: claudeFolders(in: $0)) }.excusing(.secondsSince2001),
        .of("instructions.json") {
            await AgentInstructionsSync(folders: claudeFolders(in: $0).agent) { _ in true }.instructionsList
        },
        .of("settings-carried.json") { await ClaudeSettingsSync(folders: claudeFolders(in: $0)).carriedSettings },
        .of("claude-proxy.json") {
            HostAgentProxy(secrets: claudeFolders(in: $0).agent.secrets, hostEnvironment: [:]).stored
        },
    ]

    private static let connectionsSamples: [DataFileSamples] = [
        .of("connections.json") { folder in
            try await some(ConnectionStore(folder: folder.appending(path: "connections"), log: .silent).connectionsFile)
        },
        .of("secrets--secret.json") { folder in
            let store = ConnectionStore(folder: folder.appending(path: "connections"), log: .silent)
            return try await some(store.file(of: SecretKey(connection: "shop-db", name: "TOKEN")))
        },
        .of("sign-ins--connection.json") { folder in
            let signIns = SignInFiles(folder: folder.appending(path: "sign-ins"), log: .silent)
            return try await some(signIns.file(of: "logs"))
        }.excusing(.snakeOrIdKeys),
        .of("connection-calls--calls.json") {
            ConnectionCallJournal(inMachineFolder: $0, log: .silent).stored
        }.excusing(.secondsSince2001),
    ]

    private static let flowsMovesNoticesSamples: [DataFileSamples] = [
        .of("flows-copy.json") {
            try state(FlowsKeeper.CopyFile.self, FlowsKeeper.copyFileName, in: $0)
        }.excusing(.snakeOrIdKeys, .secondsSince2001),
        .of("flow-proposals.json") { try state(FlowsKeeper.ProposalsFile.self, FlowsKeeper.proposalsFileName, in: $0) },
        .of("mac-settings.json") { try state(FlowsKeeper.SettingsFile.self, FlowsKeeper.settingsFileName, in: $0) },
        .of("moves--journal.json", bytes: .anyKeyOrder) { MoveFolders(root: $0).storedJournal(of: UUID()) },
        .of("moves-notes--note.json") { try some(MoveNotes(folder: $0).file(of: UUID().uuidString)) },
        .of("notices.json") { try state(NoticeJournalFile.self, NoticeBook.fileName, in: $0) },
        .of("places.json", bytes: .keysAdded) { PlaceBookFile.file(in: $0) },
    ]

    private static let storageSamples: [DataFileSamples] = [
        .of("project-preferences.json") { try await some(PreferencesFile(folder: $0, log: .silent).file) },
        .of("state.json", as: "project-preferences.json from this Mac's state.json") { folder in
            PreferencesFile.file(in: folder, splitFrom: folder.appending(path: "state.json"))
        },
        .of("shared-preferences--replica.json") { folder in
            try await some(ProjectFileStore<PreferencesReplicaFile>(folder: folder, log: .silent).file(of: project))
        },
        .of("backlog--replica.json") { folder in
            try await some(ProjectFileStore<BacklogFile>(folder: folder, log: .silent).file(of: project))
        }.excusing(.secondsSince2001),
        .of("review-notes--notes.json") { folder in
            try await some(ProjectFileStore<ReviewNotesFile>(folder: folder, log: .silent).file(of: project))
        },
        .of("ask-conversations--conversations.json") { folder in
            try await some(ProjectFileStore<AskConversationsFile>(folder: folder, log: .silent).file(of: project))
        },
        .of("trash-teardowns.json") { try some(TrashTeardownLedger(folder: $0, log: .silent).file) },
        .of("workspace-groups.json") { try await some(WorkspaceGroupsFile(folder: $0, log: .silent).file) },
        .of("state.json", as: "workspace-groups.json from this Mac's state.json") { folder in
            WorkspaceGroupsFile.file(in: folder, splitFrom: folder.appending(path: "state.json"))
        },
        .of("workspace-runs.json") { try await some(WorkspaceRunFile(folder: $0, log: .silent).file) }.excusing(
            .secondsSince2001
        ),
        .of("agent-starts.json") { try state(EngineChildStarts.File.self, EngineChildStarts.fileName, in: $0) },
        .of("devices.json") { try some(DeviceBookFile(folder: $0, log: .silent).stored) },
        .of("pushes.json") { try state(PushesFile.self, PushesFile.name, in: $0) },
        .of("trusted-macs.json") { ServerDeviceFiles(folder: $0).macsFile },
        .of("device-keys.json") { ServerDeviceFiles(folder: $0).keysFile },
    ]

    private static let workspacesSamples: [DataFileSamples] = [
        .of("drakkar-parent.json") { DiskWorktreeInventory.learnedParent(gitdir: $0) }.excusing(.systemMode),
        .of("root-copies.json") { RootCopyNotes.record(at: $0.appending(path: "root-copies.json")) }.excusing(
            .systemMode
        ),
        .of(".drakkar-workspace-numbers.json") { WorkspaceNumbers.file(in: $0) },
        .of(
            "workspace.json",
            file: { folder -> VersionedFile<WorkspaceConfig> in
                WorkspaceSettingsDisk.stored(folder.appending(path: WorkspaceConfig.relativePath))
            },
            write: { config, file in
                if let current = try? Data(contentsOf: file.url), case .newer(let version) = file.decode(current) {
                    throw VersionedFileError.newer(version: version)
                }
                try WorkspaceSettingsDisk.encoded(config, file: file.url).write(to: file.url)
            }
        ).excusing(.systemMode),
        .of("drakkar-folder.json") { WorktreeMarkers.copiedFolderNote(at: $0.appending(path: "drakkar-folder.json")) }
            .excusing(.systemMode),
    ]

    @Test(
        "Automation state as released Drakkars wrote it reads and is written back the same",
        arguments: automationStateSamples
    )
    func automationState(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "Automation records as released Drakkars wrote them read and are written back the same",
        arguments: automationRecordsSamples
    )
    func automationRecords(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "Claude setup and session files of released Drakkars read and are written back the same",
        arguments: claudeSamples
    )
    func claude(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "A server's connection files of released Drakkars read and are written back the same",
        arguments: connectionsSamples
    )
    func connections(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "Flow, move, notice and place files of released Drakkars read and are written back the same",
        arguments: flowsMovesNoticesSamples
    )
    func flowsMovesNotices(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "The engine's stored state of released Drakkars reads and is written back the same",
        arguments: storageSamples
    )
    func storage(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "Workspace notes and settings of released Drakkars read and are written back the same",
        arguments: workspacesSamples
    )
    func workspaces(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    #if os(Linux)
        @Test("hooks.json of released Drakkars reads and is written back the same; a newer one is replaced")
        func hooks() async throws {
            let samples = DataFileSamples.of(
                "hooks.json",
                file: { folder -> VersionedFile<HookEndpoint> in
                    HookEndpoint.stored(folder.appending(path: "hooks.json").path(percentEncoded: false))
                },
                write: { endpoint, file in try endpoint.keep(in: file.url.path(percentEncoded: false)) }
            )
            try await samples.check(in: Self.fixtures)
        }
    #endif
}
