import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("File settings store", .hangGuard)
struct SettingsStoreTests {
    @Test("Without a file the defaults are used and nothing is written")
    func defaults() async throws {
        let folder = try TempFolder()
        let store = FileSettingsStore(folder: AppSupportFolder(url: folder.url))
        #expect(await store.load() == Settings())
        #expect(
            !FileManager.default.fileExists(
                atPath: folder.url.appending(path: "settings.json").path(percentEncoded: false)
            )
        )
    }

    @Test("Saved settings are read back by a new store")
    func saveAndLoad() async throws {
        let folder = try TempFolder()
        let app = AppSupportFolder(url: folder.url.appending(path: "Drakkar", directoryHint: .isDirectory))
        var settings = Settings()
        settings.agentPaths[.claude] = "/opt/claude"
        settings.fetchIntervalMinutes = 0
        try await FileSettingsStore(folder: app).save(settings)
        #expect(await FileSettingsStore(folder: app).load() == settings)
    }

    @Test("A file with unknown and broken values keeps the rest")
    func tolerant() async throws {
        let folder = try TempFolder()
        let file = try folder.write(#"{"dockBadge": false, "cursor": "triangle", "newKey": 1}"#, to: "settings.json")
        var expected = Settings()
        expected.dockBadge = false
        #expect(await FileSettingsStore(file: file).load() == expected)
    }

    @Test("A save keeps the keys and values of a newer version this one does not know")
    func newerVersionFile() async throws {
        let folder = try TempFolder()
        let file = try folder.write(
            #"{"dockBadge": false, "cursor": "triangle", "codexPath": "/opt/codex", "panes": {"dim": true}}"#,
            to: "settings.json"
        )
        let store = FileSettingsStore(file: file)
        var changed = await store.load()
        changed.copyOnSelect = true
        try await store.save(changed)
        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(written["cursor"] == "triangle")
        #expect(written["codexPath"] == "/opt/codex")
        #expect(written["panes"] == ["dim": true])
        #expect(written["copyOnSelect"] == true)
        #expect(written["dockBadge"] == false)
    }

    @Test("A setting changed here replaces the value of a newer version this one could not read")
    func newerVersionValueChangedHere() async throws {
        let folder = try TempFolder()
        let file = try folder.write(#"{"cursor": "triangle"}"#, to: "settings.json")
        let store = FileSettingsStore(file: file)
        var changed = await store.load()
        changed.cursor = .underline
        try await store.save(changed)
        #expect(await FileSettingsStore(file: file).load().cursor == .underline)
        changed.cursor = Settings().cursor
        try await store.save(changed)
        #expect(await FileSettingsStore(file: file).load().cursor == Settings().cursor)
    }

    @Test("A file that is not JSON gives the defaults and is moved aside before a save replaces it")
    func broken() async throws {
        let folder = try TempFolder()
        let file = try folder.write("not json", to: "settings.json")
        let store = FileSettingsStore(file: file)
        #expect(await store.load() == Settings())
        let aside = folder.url.appending(path: "settings.broken.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json")
        try await store.save(Settings())
        #expect(try String(contentsOf: aside, encoding: .utf8) == "not json")
    }

    @Test("A file that cannot be read gives the defaults and a save leaves it as it was")
    func unreadable() async throws {
        let folder = try TempFolder()
        let file = try folder.write(#"{"dockBadge": false}"#, to: "settings.json")
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: file.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: file.path(percentEncoded: false)
            )
        }
        let store = FileSettingsStore(file: file)
        #expect(await store.load() == Settings())
        var changed = Settings()
        changed.copyOnSelect = true
        try await store.save(changed)
        #expect(await store.load() == changed)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: file.path(percentEncoded: false)
        )
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"dockBadge": false}"#)
    }

    @Test("Change streams start with the current settings and get every save")
    func changes() async throws {
        let folder = try TempFolder()
        let store = FileSettingsStore(folder: AppSupportFolder(url: folder.url))
        var first = await store.changes().makeAsyncIterator()
        var second = await store.changes().makeAsyncIterator()
        #expect(await first.next() == Settings())
        #expect(await second.next() == Settings())

        var changed = Settings()
        changed.copyOnSelect = true
        try await store.save(changed)
        #expect(await first.next() == changed)
        #expect(await second.next() == changed)
    }

    @Test("A failed write still reaches listeners and is reported")
    func failedWrite() async throws {
        let folder = try TempFolder()
        // A file where the folder should be makes the write fail.
        let blocker = try folder.write("", to: "blocker")
        let store = FileSettingsStore(file: blocker.appending(path: "settings.json"))
        var changes = await store.changes().makeAsyncIterator()
        _ = await changes.next()
        var changed = Settings()
        changed.dockBadge = false
        await #expect(throws: PersistenceError.self) { try await store.save(changed) }
        #expect(await changes.next() == changed)
        #expect(await store.load() == changed)
    }
}
