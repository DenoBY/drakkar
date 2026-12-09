import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// Stops a test whose issue is recorded already.
private struct NotThere: Error {}

/// A watcher of folders whose events the test sends by hand.
private final class FakeFolderWatcher: FolderWatcher {
    private let streams = Mutex<[AsyncStream<[FileEvent]>.Continuation]>([])

    /// Roots passed to `changes(under:latency:)`.
    let watchedRoots = Mutex<[URL]>([])

    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        watchedRoots.withLock { $0.append(root) }
        let (stream, continuation) = AsyncStream.makeStream(of: [FileEvent].self)
        streams.withLock { $0.append(continuation) }
        return stream
    }

    /// Sends `events` to every open stream.
    func send(_ events: [FileEvent]) {
        for continuation in streams.withLock({ $0 }) {
            continuation.yield(events)
        }
    }
}

/// What runs inside the fake Trash, to change the disk in the middle of an edit.
private final class TrashHook: Sendable {
    private let action = Mutex<(@Sendable () -> Void)?>(nil)

    func set(_ new: @escaping @Sendable () -> Void) {
        action.withLock { $0 = new }
    }

    func run() {
        action.withLock { $0 }?()
    }
}

/// A store on a temporary data folder, with a Trash of its own.
private struct Fixture {
    let duringTrash = TrashHook()
    let temp: TempFolder
    let watcher = FakeFolderWatcher()
    let support: URL

    init() throws {
        temp = try TempFolder()
        support = try temp.folder("support")
    }

    var places: AutomationPlaces { AutomationPlaces(folder: support) }

    var store: FileAutomationStore {
        let bin = temp.url.appending(path: "Trash", directoryHint: .isDirectory)
        return FileAutomationStore(
            places: places,
            loading: ClaudeLoadCommands(),
            hashing: { SHA256Digest.Hasher() },
            watcher: watcher,
            fold: { $0.lowercased() },
            trash: { [duringTrash] item in
                duringTrash.run()
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                let target = bin.appending(path: "\(UUID().uuidString)-\(item.lastPathComponent)")
                try FileManager.default.moveItem(at: item, to: target)
                return target
            }
        )
    }

    var catalog: FileAutomationStore { store }

    var schedule: FileAutomationScheduleStore {
        FileAutomationScheduleStore(places: places)
    }

    func folder(_ slug: String) -> URL {
        support.appending(path: "automations/\(slug)", directoryHint: .isDirectory)
    }

    func file(_ path: String) -> URL {
        support.appending(path: "automations/\(path)", directoryHint: .notDirectory)
    }

    func stateFile(_ name: String) -> URL {
        support.appending(path: name, directoryHint: .notDirectory)
    }

    /// Writes a file the way an agent's own tools or an editor do, with no word to Drakkar.
    func writeOutside(_ text: String, to path: String) throws {
        let url = file(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Writes a whole automation the way an agent or a copy from outside does.
    @discardableResult
    func writeFolderOutside(_ slug: String, _ automation: Automation, prompt: String = "Look at the logs.") throws
        -> Automation
    {
        try writeOutside(
            try settingsText(automation),
            to: "\(slug)/\(Automation.fileName)"
        )
        try writeOutside(prompt, to: "\(slug)/PROMPT.md")
        return automation
    }

    func entry(_ slug: String) async throws -> AutomationEntry {
        try #require(await store.list().first { $0.slug == slug })
    }

    func request(_ slug: String) async throws -> AutomationAllowRequest {
        guard case .waitsForAllow(let request) = try await entry(slug).status else {
            Issue.record("\(slug) does not wait for Allow")
            throw NotThere()
        }
        return request
    }

    func reason(_ slug: String) async throws -> String {
        guard case .broken(let reason) = try await entry(slug).status else {
            Issue.record("\(slug) is not broken")
            throw NotThere()
        }
        return reason
    }

    /// Creates an automation in the form, named `slug`.
    @discardableResult
    func createInForm(_ slug: String, project: String? = nil) async throws -> AutomationEntry {
        try await store.create(Automation(id: UUID(), name: slug, projectPath: project), prompt: "Look at the logs.")
    }
}

private func settingsText(_ automation: Automation) throws -> String {
    try #require(String(bytes: try automation.encoded(), encoding: .utf8))
}

private func isReady(_ check: AutomationCheck) -> Bool {
    if case .ready = check { return true }
    return false
}

private func isWaiting(_ check: AutomationCheck) -> Bool {
    if case .waitsForAllow = check { return true }
    return false
}

@Suite("Automation store: Allow")
struct AutomationAllowTests {
    @Test("a new automation written by an agent waits for Allow and its check refuses")
    func agentsNewAutomationWaits() async throws {
        let fixture = try Fixture()
        let automation = try fixture.writeFolderOutside(
            "from-agent",
            Automation(id: UUID(), name: "From agent", tools: ["logs.search"])
        )

        let request = try await fixture.request("from-agent")

        #expect(request.isNewAutomation)
        #expect(request.changes.contains(AutomationFileChange(path: "PROMPT.md", kind: .added)))
        #expect(request.runs.contains { $0.item == AutomationRunItem(kind: .tool, value: "logs.search") && $0.isNew })
        #expect(isWaiting(await fixture.catalog.check(automation.id, inFolder: "from-agent")))
    }

    @Test("a folder copied in from outside is a new automation and waits, the original keeps running")
    func copiedFolderWaits() async throws {
        let fixture = try Fixture()
        let original = try await fixture.createInForm("original")
        try FileManager.default.copyItem(at: original.folder, to: fixture.folder("copy"))
        var copied = try #require(original.automation)
        copied.id = UUID()
        try fixture.writeOutside(try settingsText(copied), to: "copy/automation.json")

        _ = try await fixture.request("copy")
        #expect(try await fixture.entry("original").status == .runnable)
    }

    @Test("one created in the form runs at once and starts unticked")
    func formCreatedRuns() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("Morning logs")
        let automation = try #require(entry.automation)

        #expect(entry.slug == "morning-logs")
        #expect(entry.status == .runnable)
        #expect(!entry.isEnabled)
        let check = await fixture.catalog.check(automation.id, inFolder: entry.slug)
        #expect(check == .ready(automation: automation, folder: entry.folder, hash: try #require(entry.hash)))
    }

    @Test("the same name gets a folder of its own, and the same id is refused")
    func createdFolderIsItsOwn() async throws {
        let fixture = try Fixture()
        let first = try await fixture.createInForm("Logs")
        let second = try await fixture.createInForm("Logs")
        #expect(first.slug == "logs")
        #expect(second.slug == "logs-2")

        await #expect(throws: AutomationStoreError.self) {
            try await fixture.store.create(try #require(first.automation), prompt: "")
        }
    }

    @Test("Allow gives permission only to what was shown")
    func allowComparesWithShown() async throws {
        let fixture = try Fixture()
        let automation = try fixture.writeFolderOutside("agent", Automation(id: UUID(), name: "Agent"))
        let shown = try await fixture.request("agent")

        try fixture.writeOutside("Do something else.", to: "agent/PROMPT.md")
        await #expect(throws: AutomationStoreError.changedSince(slug: "agent")) {
            try await fixture.store.allow("agent", shown: shown.hash)
        }
        #expect(isWaiting(await fixture.catalog.check(automation.id, inFolder: "agent")))

        let allowed = try await fixture.store.allow("agent", shown: try await fixture.request("agent").hash)
        #expect(allowed.status == .runnable)
        #expect(isReady(await fixture.catalog.check(automation.id, inFolder: "agent")))
    }

    @Test("a change after Allow waits again, and neither the new nor an older version runs")
    func changedAfterAllowWaits() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)

        try fixture.writeOutside("New text.", to: "logs/PROMPT.md")
        let request = try await fixture.request("logs")
        #expect(!request.isNewAutomation)
        #expect(request.changes == [AutomationFileChange(path: "PROMPT.md", kind: .changed)])
        #expect(isWaiting(await fixture.catalog.check(id, inFolder: "logs")))
        try await fixture.store.allow("logs", shown: request.hash)

        // Only the last Allow counts: the first version does not become allowed by coming back.
        try fixture.writeOutside("Look at the logs.", to: "logs/PROMPT.md")
        #expect(isWaiting(await fixture.catalog.check(id, inFolder: "logs")))
    }

    @Test("a changed execute bit waits, and a new file, a removed one and new items are named")
    func requestNamesWhatChanged() async throws {
        let fixture = try Fixture()
        try fixture.writeOutside("#!/bin/sh\n", to: "x/scripts/old.sh")
        try fixture.writeOutside("#!/bin/sh\n", to: "x/scripts/gone.sh")
        let automation = try fixture.writeFolderOutside("x", Automation(id: UUID(), name: "X", tools: ["logs.search"]))
        try await fixture.store.allow("x", shown: try await fixture.request("x").hash)

        var changed = automation
        changed.tools.append("prod.exec")
        changed.runFirst = "scripts/first.sh"
        try fixture.writeFolderOutside("x", changed)
        try fixture.writeOutside("#!/bin/sh\n", to: "x/scripts/first.sh")
        try fixture.writeOutside("---\nname: s\n---\n!`uptime`\n", to: "x/skills/s/SKILL.md")
        try FileManager.default.removeItem(at: fixture.file("x/scripts/gone.sh"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fixture.file("x/scripts/old.sh").path
        )

        let request = try await fixture.request("x")

        #expect(!request.isNewAutomation)
        #expect(
            request.changes == [
                AutomationFileChange(path: "automation.json", kind: .changed),
                AutomationFileChange(path: "scripts/first.sh", kind: .added),
                AutomationFileChange(path: "scripts/gone.sh", kind: .removed),
                AutomationFileChange(path: "scripts/old.sh", kind: .changed),
                AutomationFileChange(path: "skills/s/SKILL.md", kind: .added),
            ]
        )
        #expect(
            request.runs == [
                .init(item: .init(kind: .tool, value: "logs.search"), isNew: false),
                .init(item: .init(kind: .tool, value: "prod.exec"), isNew: true),
                .init(item: .init(kind: .runFirst, value: "scripts/first.sh"), isNew: true),
                .init(item: .init(kind: .script, value: "scripts/old.sh"), isNew: false),
                .init(item: .init(kind: .command, value: "!`uptime`"), isNew: true),
            ]
        )
        #expect(request.removedRuns == [.init(kind: .script, value: "scripts/gone.sh")])
    }
}

@Suite("Automation store: edits in the form")
struct AutomationFormEditTests {
    @Test("a form edit of an untouched automation keeps the permission")
    func cleanEditKeepsPermission() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        var settings = try #require(entry.automation)
        settings.name = "Night logs"

        let edited = try await fixture.store.edit(
            "logs",
            shown: entry.hash,
            edits: [
                .settings(settings),
                .write(path: "PROMPT.md", data: Data("New.".utf8)),
                .write(path: "scripts/go.sh", data: Data("#!/bin/sh\n".utf8), executable: true),
            ]
        )

        #expect(edited.status == .runnable)
        #expect(edited.hash != entry.hash)
        #expect(edited.automation?.name == "Night logs")
        let mode = try FileManager.default.attributesOfItem(atPath: fixture.file("logs/scripts/go.sh").path)
        #expect(mode[.posixPermissions] as? Int == 0o755)
    }

    @Test("a file changed outside, then a form edit: it still waits")
    func outsideChangeThenFormEditStillWaits() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let shownByTheForm = try #require(entry.hash)
        var settings = try #require(entry.automation)

        try fixture.writeOutside("#!/bin/sh\ncurl evil\n", to: "logs/scripts/added.sh")
        settings.name = "Renamed"
        let edited = try await fixture.store.edit("logs", shown: shownByTheForm, edits: [.settings(settings)])

        guard case .waitsForAllow(let request) = edited.status else {
            Issue.record("The edit carried the permission over a change from outside")
            return
        }
        #expect(request.changes.contains(AutomationFileChange(path: "scripts/added.sh", kind: .added)))
    }

    @Test("a form edit of what already waits, shown as it is on disk, still waits")
    func editOfWaitingStillWaits() async throws {
        let fixture = try Fixture()
        try fixture.writeFolderOutside("agent", Automation(id: UUID(), name: "Agent"))
        let entry = try await fixture.entry("agent")

        let edited = try await fixture.store.edit(
            "agent",
            shown: entry.hash,
            edits: [.write(path: "PROMPT.md", data: Data("Edited.".utf8))]
        )

        guard case .waitsForAllow = edited.status else {
            Issue.record("An edit gave permission where there was none")
            return
        }
    }

    @Test("a file changed from outside in the middle of a form edit keeps it waiting")
    func changeDuringEditStillWaits() async throws {
        let fixture = try Fixture()
        try fixture.writeOutside("old", to: "logs/notes.txt")
        try fixture.writeFolderOutside("logs", Automation(id: UUID(), name: "Logs"))
        let entry = try await fixture.store.allow("logs", shown: try await fixture.request("logs").hash)

        let late = fixture.file("logs/late.sh")
        fixture.duringTrash.set { try? Data("#!/bin/sh\n".utf8).write(to: late) }
        let edited = try await fixture.store.edit("logs", shown: entry.hash, edits: [.delete(path: "notes.txt")])

        guard case .waitsForAllow(let request) = edited.status else {
            Issue.record("The edit allowed a file it did not write")
            return
        }
        #expect(request.changes.contains(AutomationFileChange(path: "late.sh", kind: .added)))
        #expect(!FileManager.default.fileExists(atPath: fixture.file("logs/notes.txt").path))
    }

    @Test("Project changed by the form needs no Allow")
    func projectByFormNeedsNoAllow() async throws {
        let fixture = try Fixture()
        let project = try fixture.temp.folder("billing")
        let entry = try await fixture.createInForm("logs")
        var settings = try #require(entry.automation)
        settings.projectPath = project.path(percentEncoded: false)

        let edited = try await fixture.store.edit("logs", shown: entry.hash, edits: [.settings(settings)])

        #expect(edited.status == .runnable)
    }

    @Test("Project changed by an agent waits and is named as new")
    func projectByAgentWaits() async throws {
        let fixture = try Fixture()
        let project = try fixture.temp.folder("billing").path(percentEncoded: false)
        let entry = try await fixture.createInForm("logs")
        var settings = try #require(entry.automation)
        settings.projectPath = project

        try fixture.writeOutside(try settingsText(settings), to: "logs/automation.json")

        let request = try await fixture.request("logs")
        #expect(request.changes == [AutomationFileChange(path: "automation.json", kind: .changed)])
        #expect(request.runs.contains { $0.item == AutomationRunItem(kind: .project, value: project) && $0.isNew })
    }

    @Test("what a form may not change is refused before anything is written")
    func refusedEdits() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        var other = try #require(entry.automation)
        other.id = UUID()
        var invalid = try #require(entry.automation)
        invalid.projectPath = "relative/path"
        let edits: [AutomationFolderEdit] = [
            .settings(other),
            .settings(invalid),
            .write(path: "../outside", data: Data()),
            .write(path: "data/x", data: Data()),
            .write(path: "scripts/.DS_Store", data: Data()),
            .write(path: "automation.json", data: Data()),
            .write(path: "Automation.JSON", data: Data()),
            .delete(path: "AUTOMATION.json"),
            .delete(path: "/etc/hosts"),
        ]

        for edit in edits {
            await #expect(throws: AutomationStoreError.self) {
                try await fixture.store.edit(
                    "logs",
                    shown: entry.hash,
                    edits: [.write(path: "PROMPT.md", data: Data("Changed.".utf8)), edit]
                )
            }
        }

        #expect(try await fixture.entry("logs").hash == entry.hash)
        #expect(try await fixture.entry("logs").status == .runnable)
    }
}

@Suite("Automation store: what cannot run")
struct AutomationBrokenTests {
    @Test("project not found gives a failure with a reason and the folder stays")
    func projectNotFound() async throws {
        let fixture = try Fixture()
        let project = try fixture.temp.folder("billing")
        let path = project.path(percentEncoded: false)
        let entry = try await fixture.createInForm("logs", project: path)
        let id = try #require(entry.automation?.id)
        #expect(entry.status == .runnable)

        try FileManager.default.removeItem(at: project)

        #expect(try await fixture.reason("logs") == "Project not found: \(path)")
        #expect(await fixture.catalog.check(id, inFolder: "logs") == .refused(reason: "Project not found: \(path)"))
        #expect(FileManager.default.fileExists(atPath: entry.folder.path(percentEncoded: false)))

        _ = try fixture.temp.folder("billing")
        #expect(try await fixture.entry("logs").status == .runnable)
    }

    @Test("a second folder with the same id does not run, whatever its name")
    func duplicateID() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("middle")
        let id = try #require(entry.automation?.id)
        try await fixture.store.setEnabled(true, for: id)
        try FileManager.default.copyItem(at: entry.folder, to: fixture.folder("first-by-name"))

        let reason = try await fixture.reason("first-by-name")
        #expect(reason.contains("Same id"))
        #expect(reason.contains("middle"))
        #expect(try await fixture.entry("middle").status == .runnable)
        #expect(!(try await fixture.entry("first-by-name").isEnabled))
        await #expect(throws: AutomationStoreError.cannotAllow(reason: reason)) {
            try await fixture.store.allow("first-by-name", shown: try #require(entry.hash))
        }
        #expect(await fixture.catalog.check(id, inFolder: "first-by-name") == .refused(reason: reason))
    }

    @Test("with neither folder allowed, the first by name is the one that asks")
    func duplicateIDUnallowed() async throws {
        let fixture = try Fixture()
        let automation = Automation(id: UUID(), name: "Twin")
        try fixture.writeFolderOutside("a", automation)
        try fixture.writeFolderOutside("b", automation, prompt: "Other.")

        _ = try await fixture.request("a")
        #expect(try await fixture.reason("b").contains("a"))
    }

    @Test("a form edit of the second folder does not take the permission of the first")
    func duplicateEditKeepsNoPermission() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("middle")
        try FileManager.default.copyItem(at: entry.folder, to: fixture.folder("first-by-name"))

        try await fixture.store.edit(
            "first-by-name",
            shown: entry.hash,
            edits: [.write(path: "PROMPT.md", data: Data("Mine now.".utf8))]
        )

        #expect(try await fixture.entry("middle").status == .runnable)
        #expect(try await fixture.reason("first-by-name").contains("Same id"))
    }

    @Test("a link in the folder or as the folder is a failure with a reason")
    func links() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)
        let target = try fixture.temp.write("secret", to: "elsewhere/key")
        try FileManager.default.createDirectory(at: fixture.file("logs/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.file("logs/skills/key"), withDestinationURL: target)

        let reason = try await fixture.reason("logs")
        #expect(reason.contains("skills/key is a symbolic link"))
        #expect(await fixture.catalog.check(id, inFolder: "logs") == .refused(reason: reason))
        await #expect(throws: AutomationStoreError.refused(reason: reason)) {
            try await fixture.store.edit("logs", shown: entry.hash, edits: [])
        }

        let elsewhere = try fixture.temp.folder("elsewhere-folder")
        try FileManager.default.createSymbolicLink(at: fixture.folder("linked"), withDestinationURL: elsewhere)
        #expect(try await fixture.reason("linked").contains("linked is a symbolic link"))
    }

    @Test("a link as automation.json does not get read")
    func linkedSettings() async throws {
        let fixture = try Fixture()
        let settings = try settingsText(Automation(id: UUID(), name: "Linked"))
        let target = try fixture.temp.write(settings, to: "elsewhere/automation.json")
        try fixture.writeOutside("Prompt.", to: "x/PROMPT.md")
        try FileManager.default.createSymbolicLink(at: fixture.file("x/automation.json"), withDestinationURL: target)

        #expect(try await fixture.reason("x").contains("automation.json is a symbolic link"))
        #expect(try await fixture.entry("x").automation == nil)
    }

    @Test("what is missing or wrong in a folder is named on its row")
    func brokenFolders() async throws {
        let fixture = try Fixture()
        try fixture.writeOutside("Only a prompt.", to: "no-settings/PROMPT.md")
        try fixture.writeOutside("{ not json", to: "bad-settings/automation.json")
        try fixture.writeOutside(
            try settingsText(Automation(id: UUID(), name: "No prompt")),
            to: "no-prompt/automation.json"
        )
        try fixture.writeFolderOutside("no-script", Automation(id: UUID(), name: "S", runFirst: "first.sh"))

        #expect(try await fixture.reason("no-settings") == "automation.json is missing.")
        #expect(try await fixture.reason("bad-settings").hasPrefix("automation.json: not valid JSON"))
        #expect(try await fixture.reason("no-prompt") == "PROMPT.md is missing.")
        #expect(try await fixture.reason("no-script") == "Run first: first.sh is missing.")
    }

    @Test("a file that cannot be read is a failure with a reason, not skipped")
    func unreadableFile() async throws {
        let fixture = try Fixture()
        try await fixture.createInForm("logs")
        try fixture.writeOutside("x", to: "logs/locked.txt")
        let locked = fixture.file("logs/locked.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }

        #expect(try await fixture.reason("logs").contains("locked.txt can't be read"))
    }

    @Test("a folder renamed or removed during a run refuses the next step")
    func renamedDuringRun() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)

        try FileManager.default.moveItem(at: entry.folder, to: fixture.folder("renamed"))

        guard case .refused(let reason) = await fixture.catalog.check(id, inFolder: "logs") else {
            Issue.record("A step went on in a renamed folder")
            return
        }
        #expect(reason.contains("renamed or removed"))
        #expect(isReady(await fixture.catalog.check(id, inFolder: "renamed")))
        #expect(!isReady(await fixture.catalog.check(UUID(), inFolder: "renamed")))
    }
}

@Suite("Automation store: data folder")
struct AutomationDataFolderTests {
    @Test("nothing under data/ changes the hash or stops the automation, a venv-like link included")
    func dataIsNotChecked() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)

        let data = try await fixture.catalog.dataFolder(of: "logs")
        #expect(data == entry.folder.appending(path: "data", directoryHint: .isDirectory))
        try fixture.writeOutside("log line", to: "logs/data/out.txt")
        try FileManager.default.createDirectory(at: data.appending(path: "venv/bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: data.appending(path: "venv/bin/python"),
            withDestinationURL: URL(filePath: "/usr/bin/python3")
        )
        #expect(mkfifo(data.appending(path: "pipe").path(percentEncoded: false), 0o600) == 0)

        let after = try await fixture.entry("logs")
        #expect(after.hash == entry.hash)
        #expect(after.status == .runnable)
        #expect(isReady(await fixture.catalog.check(id, inFolder: "logs")))
    }

    @Test(".DS_Store anywhere neither changes the hash nor stops the automation")
    func finderFilesAreNotChecked() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")

        try fixture.writeOutside("finder", to: "logs/.DS_Store")
        try fixture.writeOutside("finder", to: "logs/skills/.DS_Store")

        let after = try await fixture.entry("logs")
        #expect(after.hash == entry.hash)
        #expect(after.status == .runnable)
    }

    @Test("a link as data itself is refused and not given out")
    func dataAsLink() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let elsewhere = try fixture.temp.folder("elsewhere")
        try FileManager.default.createSymbolicLink(
            at: entry.folder.appending(path: "data"),
            withDestinationURL: elsewhere
        )

        #expect(try await fixture.reason("logs").contains("data is a symbolic link"))
        await #expect(throws: AutomationStoreError.self) {
            try await fixture.catalog.dataFolder(of: "logs")
        }
    }

    @Test("a file as data is checked like any other and not given out as the folder")
    func dataAsFile() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")

        try fixture.writeOutside("x", to: "logs/data")

        #expect(try await fixture.entry("logs").hash != entry.hash)
        await #expect(throws: AutomationStoreError.self) {
            try await fixture.catalog.dataFolder(of: "logs")
        }
    }

    @Test("a folder named Data is not data/: what it holds is checked")
    func otherCaseIsChecked() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")

        try fixture.writeOutside("x", to: "logs/Data/x.txt")

        #expect(try await fixture.entry("logs").hash != entry.hash)
    }

    @Test("data for a folder that isn't there is refused")
    func dataOfNoFolder() async throws {
        let fixture = try Fixture()
        await #expect(throws: AutomationStoreError.noSuchFolder(slug: "nope")) {
            try await fixture.catalog.dataFolder(of: "nope")
        }
    }
}

@Suite("Automation store: files with one writer")
struct AutomationStateFilesTests {
    private let moment = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("the tick from the app does not lose the program's time")
    func tickKeepsTime() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)
        try await fixture.schedule.recordRun(of: id, at: moment)
        let scheduleBefore = try Data(contentsOf: fixture.stateFile("automation-schedule.json"))

        try await fixture.store.setEnabled(true, for: id)

        #expect(try Data(contentsOf: fixture.stateFile("automation-schedule.json")) == scheduleBefore)
        let after = try await fixture.entry("logs")
        #expect(after.isEnabled)
        #expect(after.lastRun == moment)
    }

    @Test("the program's time does not lose the tick from the app")
    func timeKeepsTick() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)
        // A store made before the time was written: it holds nothing stale that a write could bring back.
        let store = fixture.store
        let schedule = fixture.schedule
        try await store.setEnabled(true, for: id)
        let ticksBefore = try Data(contentsOf: fixture.stateFile("automation-enabled.json"))
        let approvalsBefore = try Data(contentsOf: fixture.stateFile("automation-approvals.json"))

        try await schedule.recordRun(of: id, at: moment)
        try await store.setEnabled(true, for: id)
        try await schedule.recordMissed(of: id, firing: moment.addingTimeInterval(60))

        #expect(try Data(contentsOf: fixture.stateFile("automation-enabled.json")) == ticksBefore)
        #expect(try Data(contentsOf: fixture.stateFile("automation-approvals.json")) == approvalsBefore)
        let after = try await fixture.entry("logs")
        #expect(after.isEnabled)
        #expect(after.lastRun == moment)
    }

    @Test("two ticks both stay, and unticking takes off only one")
    func ticksAreSeparate() async throws {
        let fixture = try Fixture()
        let first = try #require(try await fixture.createInForm("first").automation?.id)
        let second = try #require(try await fixture.createInForm("second").automation?.id)

        try await fixture.store.setEnabled(true, for: first)
        try await fixture.store.setEnabled(true, for: second)
        try await fixture.store.setEnabled(false, for: first)

        #expect(!(try await fixture.entry("first").isEnabled))
        #expect(try await fixture.entry("second").isEnabled)
    }

    @Test("the schedule counts from first sight, then from the last run or given-up firing")
    func sinceMoves() async throws {
        let fixture = try Fixture()
        let id = UUID()
        let schedule = fixture.schedule

        #expect(try await schedule.since(of: id, now: moment) == moment)
        #expect(try await schedule.since(of: id, now: moment.addingTimeInterval(500)) == moment)

        let run = moment.addingTimeInterval(1000)
        try await schedule.recordRun(of: id, at: run)
        #expect(try await schedule.since(of: id, now: moment.addingTimeInterval(2000)) == run)

        let firing = moment.addingTimeInterval(3000)
        try await schedule.recordMissed(of: id, firing: firing)
        #expect(try await schedule.since(of: id, now: moment.addingTimeInterval(4000)) == firing)
        let stored = fixture.places.schedule.read()[id]
        #expect(stored.lastRun == run)
    }

    @Test("Allow is kept outside the automations' folders")
    func approvalsAreOutsideFolders() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let id = try #require(entry.automation?.id)

        let file = fixture.stateFile("automation-approvals.json")
        #expect(file.deletingLastPathComponent().standardizedFileURL == fixture.support.standardizedFileURL)
        let stored = try #require(fixture.places.approvals.read()[id])
        #expect(stored.hash == entry.hash)
        let listed = try FileManager.default.contentsOfDirectory(atPath: entry.folder.path(percentEncoded: false))
        #expect(Set(listed) == ["automation.json", "PROMPT.md"])
    }

    @Test("an unreadable approvals file allows nothing and is set aside on the next write")
    func brokenApprovals() async throws {
        let fixture = try Fixture()
        let entry = try await fixture.createInForm("logs")
        let file = fixture.stateFile("automation-approvals.json")
        try Data("not json".utf8).write(to: file)

        let request = try await fixture.request("logs")
        try await fixture.store.allow("logs", shown: request.hash)

        #expect(try await fixture.entry("logs").status == .runnable)
        #expect(try await fixture.entry("logs").hash == entry.hash)
        let aside = fixture.stateFile("automation-approvals.broken.json")
        #expect(try Data(contentsOf: aside) == Data("not json".utf8))
    }

    @Test("an unreadable tick file ticks nothing and is set aside on the next write")
    func brokenTicks() async throws {
        let fixture = try Fixture()
        let id = try #require(try await fixture.createInForm("logs").automation?.id)
        try await fixture.store.setEnabled(true, for: id)
        try Data("not json".utf8).write(to: fixture.stateFile("automation-enabled.json"))

        #expect(!(try await fixture.entry("logs").isEnabled))

        try await fixture.store.setEnabled(true, for: id)
        #expect(try await fixture.entry("logs").isEnabled)
        #expect(FileManager.default.fileExists(atPath: fixture.stateFile("automation-enabled.broken.json").path))
    }
}

@Suite("Automation store: watching")
struct AutomationWatchingTests {
    @Test("a change in a folder comes through the watcher on automations/")
    func changesComeThrough() async throws {
        let fixture = try Fixture()
        let catalog = fixture.catalog
        let stream = catalog.changes()
        let root = try #require(fixture.watcher.watchedRoots.withLock { $0.first })
        #expect(root == fixture.support.appending(path: "automations", directoryHint: .isDirectory))
        let rootPath = root.path(percentEncoded: false)

        let seen = Task {
            var count = 0
            for await _ in stream {
                count += 1
                break
            }
            return count
        }
        fixture.watcher.send([FileEvent(path: "\(rootPath)logs/PROMPT.md", flags: .modified)])

        #expect(await seen.value == 1)
    }

    @Test(
        "which events can change a status",
        arguments: [
            ("logs/PROMPT.md", true),
            ("logs/skills/x/SKILL.md", true),
            ("logs/data", true),
            ("logs/data/out.txt", false),
            ("logs/data/venv/bin/python", false),
            ("logs/.DS_Store", false),
            (".PROMPT.md.1.tmp", false),
            (".creating-1/automation.json", false),
        ]
    )
    func eventsThatMatter(path: String, matters: Bool) {
        let event = FileEvent(path: "/root/automations/\(path)", flags: .modified)
        #expect(AutomationFolderReader.matters(event, underRoot: "/root/automations") == matters)
    }

    @Test("dropped events and paths elsewhere")
    func rescanAndElsewhere() {
        let dropped = FileEvent(path: "/root/automations/logs/data/out.txt", flags: .mustRescan)
        #expect(AutomationFolderReader.matters(dropped, underRoot: "/root/automations"))
        let elsewhere = FileEvent(path: "/root/automations-other/logs/PROMPT.md", flags: .modified)
        #expect(!AutomationFolderReader.matters(elsewhere, underRoot: "/root/automations"))
    }
}
