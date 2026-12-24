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
        },
        .of("connections-allowed.json") { folder in
            let config = ConnectionsConfig(folder: AppSupportFolder(url: folder), keychain: FakeKeychain())
            return await config.storedFile(folder.appending(path: "connections-allowed.json"))
        },
        .of("connections-moving.json") { ConnectionsConfig.renamesFile($0.appending(path: "connections-moving.json")) },
        .of("connection-requests.json") { folder in
            await ConnectionsConfig(folder: AppSupportFolder(url: folder), keychain: FakeKeychain()).requestsFile.file
        },
        .of("connections-sign-in-renames.json") { SignInRenameQueue(folder: AppSupportFolder(url: $0)).stored },
    ]

    private static let machineSamples: [DataFileSamples] = [
        .of("machines.json") { FileMachineList.stored($0.appending(path: "machines.json")) },
        .of("machines--cache.json") { folder in
            await FileMachineCache(folder: AppSupportFolder(url: folder)).cacheFile(in: folder)
        },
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
        .of("state.json") { FileAppStateStore.file(at: $0.appending(path: "state.json")) },
        .of("settings.json") { FileSettingsStore(file: $0.appending(path: FileSettingsStore.fileName)).file },
        .of("last-drakkar.json") { LastDrakkar(folder: AppSupportFolder(url: $0)).file },
    ]

    private static let flowSamples: [DataFileSamples] = [
        .of("flow-plugins--imported.json") { folder in
            let importer = FlowPluginImporter(
                folder: AppSupportFolder(url: folder),
                git: TempRepository.client,
                claudeHome: folder.appending(path: "home")
            )
            return await importer.sourcesFile
        },
        .of("flow-approvals.json") { FlowApprovals.file($0.appending(path: FlowApprovals.fileName)) },
        .of("flow-plugin-approvals.json") {
            FlowApprovals.file($0.appending(path: FlowPluginImporter.approvalsName))
        },
        .of("flow-history--authors.json") { FlowVersionAuthors.file(in: $0) },
        .of("flow-requests.json") { folder in
            await FileFlowStore(folder: AppSupportFolder(url: folder), watcher: FakeFileWatcher()).requestsFile.file
        },
        .of("flow-activity.json") { FlowActivity.file(in: AppSupportFolder(url: $0)) },
        .of(
            "flows--flow.json",
            file: { folder -> VersionedFile<JSONValue> in
                VersionedFile(
                    url: folder.appending(path: FlowFile.manifestName),
                    versions: FileFlowStore.ManifestVersions.self,
                    stamp: .implied
                )
            },
            write: { manifest, file in
                try file.keepOlderCopy()
                let parsed = try FlowFile.parseManifest(JSONEncoder().encode(manifest), reserved: [])
                try FlowFile.serialize(parsed).write(to: file.url)
            }
        ),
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

    @Test(
        "This Mac's automation state of released Drakkars reads and is written back the same",
        arguments: automationSamples
    )
    func automations(_ samples: DataFileSamples) async throws {
        try await samples.check(in: Self.fixtures)
    }
}
