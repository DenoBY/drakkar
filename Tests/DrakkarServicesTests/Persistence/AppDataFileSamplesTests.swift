import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// Every kind of the app's data files against the files released Drakkars wrote, `Fixtures/DataFiles/v<X.Y.Z>/`: the
/// current version reads and is written back as it was, a newer one is left alone, an older one is upgraded once or set
/// aside.
@Suite("App data files: the samples of released versions")
struct AppDataFileSamplesTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/DataFiles", directoryHint: .isDirectory)

    private static let connectionSamples: [DataFileSamples] = [
        .of("connection-calls.json") { ConnectionServices.callJournal(of: AppSupportFolder(url: $0)).stored },
        .of("connections.json") { folder in
            let config = ConnectionsConfig(folder: AppSupportFolder(url: folder), keychain: FakeKeychain())
            return await config.storedFile(folder.appending(path: "connections.json"))
        }.excusing(.snakeOrIdKeys),
        .of("connections-allowed.json") { folder in
            let config = ConnectionsConfig(folder: AppSupportFolder(url: folder), keychain: FakeKeychain())
            return await config.storedFile(folder.appending(path: "connections-allowed.json"))
        }.excusing(.snakeOrIdKeys),
        .of("connections-moving.json") { ConnectionsConfig.renamesFile($0.appending(path: "connections-moving.json")) },
        .of("connection-requests.json") { folder in
            await ConnectionsConfig(folder: AppSupportFolder(url: folder), keychain: FakeKeychain()).requestsFile.file
        }.excusing(.snakeOrIdKeys, .secondsSince2001),
        .of("connections-sign-in-renames.json") { SignInRenameQueue(folder: AppSupportFolder(url: $0)).stored },
    ]

    private static let machineSamples: [DataFileSamples] = [
        .of("machines.json") { FileMachineList.stored($0.appending(path: "machines.json")) }.excusing(.snakeOrIdKeys),
        .of("machines--cache.json") { folder in
            await FileMachineCache(folder: AppSupportFolder(url: folder)).cacheFile(in: folder)
        }.excusing(.snakeOrIdKeys),
        .of("machines--held-notes.json") { folder in
            await FileMachineCache(folder: AppSupportFolder(url: folder)).heldNotesFile(in: folder)
        },
        .of("machines--cache.json", as: "machines--held-notes.json from cache.json") { folder in
            await FileMachineCache(folder: AppSupportFolder(url: folder)).heldNotesFile(in: folder)
        },
        .of("machines--seen.json") { folder in
            await FileMachineCache(folder: AppSupportFolder(url: folder)).seenFile(in: folder)
        },
        .of("machines--cache.json", as: "machines--seen.json from cache.json") { folder in
            await FileMachineCache(folder: AppSupportFolder(url: folder)).seenFile(in: folder)
        },
        .of("state.json", bytes: .keysAdded) {
            FileAppStateStore.file(at: $0.appending(path: "state.json"))
        }.excusing(.snakeOrIdKeys, .secondsSince2001),
        .of("settings.json") { FileSettingsStore(file: $0.appending(path: FileSettingsStore.fileName)).file },
        .of("last-drakkar.json") { LastDrakkar(folder: AppSupportFolder(url: $0)).file },
    ]

    private static let flowSamples: [DataFileSamples] = [
        .of("flow-approvals.json") { FlowApprovals.file($0.appending(path: FlowApprovals.fileName)) },
        .of("flow-history--authors.json") { FlowVersionAuthors.file(in: $0) },
        .of("flow-requests.json") { folder in
            await FileFlowStore(folder: AppSupportFolder(url: folder), watcher: FakeFileWatcher(), oldFlows: nil)
                .requestsFile.file
        }.excusing(.snakeOrIdKeys, .secondsSince2001),
        .of("flow-activity.json") { FlowActivity.file(in: AppSupportFolder(url: $0)) },
    ]

    private static let automationSamples: [DataFileSamples] = [
        .of("automation-change-notices.json") { SharedAutomationFiles(folder: $0).changeNotices.stored },
        .of("automation-app-change-notices.json") { SharedAutomationFiles(folder: $0).appChangeNotices.stored },
    ]

    @Test(
        "The app's connection files of released Drakkars read and are written back the same",
        arguments: connectionSamples
    )
    func connections(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test(
        "Machines, window state and settings of released Drakkars read and are written back the same",
        arguments: machineSamples
    )
    func machines(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    @Test("The app's flow files of released Drakkars read and are written back the same", arguments: flowSamples)
    func flows(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }

    /// Its lines were other files, so the file is no version of today's `flow.json`: the whole folder is taken over.
    @Test("The flow.json of a released Drakkar is taken over with its folder, which stays in the history as it was")
    func oldFlow() async throws {
        let sample = try Data(contentsOf: Self.fixtures.appending(path: "v0.4.0/flows--flow.json"))
        let temp = try TempFolder()
        try temp.write("---\nkind: rule\ntitle: Tests\n---\n\nRun the tests.\n", to: "flows/default/tests.md")
        let file = temp.url.appending(path: "flows/default/\(FlowFile.manifestName)")
        try sample.write(to: file)
        let folder = AppSupportFolder(url: temp.url)
        let store = FileFlowStore(folder: folder, watcher: FakeFileWatcher(), oldFlows: ClaudeOldFlows())
        let flow = try #require(await store.load().flow("default"))
        #expect(flow.name == "Default" && flow.lines.map(\.id) == ["rules/tests.md"])
        #expect(flow.groups == [FlowGroup(id: "strict", name: "Strict", about: "Only for releases.", enabled: false)])

        let written = try Data(contentsOf: file)
        #expect(try JSONDecoder().decode(JSONValue.self, from: written)["version"] == 2)
        let again = FileFlowStore(folder: folder, watcher: FakeFileWatcher(), oldFlows: ClaudeOldFlows())
        #expect(await again.load().flow("default") == flow)
        #expect(try Data(contentsOf: file) == written)

        let history = temp.url.appending(path: "flow-history/default", directoryHint: .isDirectory)
        let kept = try FileManager.default.contentsOfDirectory(atPath: history.path(percentEncoded: false))
            .filter { $0.hasPrefix(".folder-") }
        #expect(kept.count == 1)
        let old = history.appending(path: "\(kept.first ?? "")/\(FlowFile.manifestName)")
        #expect(try Data(contentsOf: old) == sample)
    }

    @Test("A flow's folder of a released Drakkar reads whole, and its flow.json is written back the same")
    func flowFolder() async throws {
        let temp = try TempFolder()
        try FileManager.default.copyItem(
            at: Self.fixtures.appending(path: "v0.12.0/flows"),
            to: temp.url.appending(path: "flows")
        )
        let file = temp.url.appending(path: "flows/default/\(FlowFile.manifestName)")
        let sample = try Data(contentsOf: file)
        let store = FileFlowStore(
            folder: AppSupportFolder(url: temp.url),
            watcher: FakeFileWatcher(),
            oldFlows: ClaudeOldFlows()
        )
        let snapshot = await store.load()
        #expect(snapshot.issues.isEmpty)
        let flow = try #require(snapshot.flow("default"))
        #expect(
            flow.lines.map(\.id) == ["rules/use-tabs.md", "rules/old.md", "claude/hooks/gate", "codex/skills/tests"]
        )
        #expect(flow.lines.map(\.enabled) == [true, false, true, true])
        #expect(flow.lines.last?.files.map(\.path) == ["scripts/run.sh"])
        #expect(flow.groups == [FlowGroup(id: "strict", name: "Strict", about: "Only for releases.", enabled: false)])

        try await store.renameFlow("default", to: flow.name)
        #expect(try Data(contentsOf: file) == sample)
    }

    @Test(
        "This Mac's automation state of released Drakkars reads and is written back the same",
        arguments: automationSamples
    )
    func automations(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }
}
