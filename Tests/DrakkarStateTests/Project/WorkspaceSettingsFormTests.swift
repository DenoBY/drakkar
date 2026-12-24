import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The projects' workspace settings on the disk, with what the test holds: the edits that keep `.drakkar/workspace/`
/// out of git, which fail once let go, and one read of what the copy list finds.
private final class HeldSettings: WorkspaceSettingsStore {
    private let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)
    private let edits = Mutex<(gates: [ExcludeEdit: Latch], waiting: Set<ExcludeEdit>)>(([:], []))
    /// The pattern whose next read of matches waits, then finds it `notFound`; the read waiting now.
    private let matches = Mutex<(pattern: String?, isHolding: Bool)>((nil, false))
    private let matchGate = Latch()

    func isWaiting(_ edit: ExcludeEdit) -> Bool {
        edits.withLock { $0.waiting.contains(edit) }
    }

    /// Lets `edit` go, failing.
    func fail(_ edit: ExcludeEdit) {
        gate(of: edit).open()
    }

    /// Holds the next read of matches that asks about `pattern`.
    func holdMatches(of pattern: String) {
        matches.withLock { $0.pattern = pattern }
    }

    var holdsMatches: Bool { matches.withLock { $0.isHolding } }

    /// Lets the read held go, with `notFound` for its pattern, as the disk said before the file appeared.
    func releaseMatches() {
        matchGate.open()
    }

    private func gate(of edit: ExcludeEdit) -> Latch {
        edits.withLock { state in
            if let gate = state.gates[edit] { return gate }
            let gate = Latch()
            state.gates[edit] = gate
            return gate
        }
    }

    func files(of project: URL, copyListFiles: [String]) async throws -> WorkspaceSettingsFiles {
        await disk.files(of: project, copyListFiles: copyListFiles)
    }

    func write(_ write: WorkspaceConfigWrite, in project: URL) async throws -> Data? {
        try await disk.write(write, in: project)
    }

    func excludedDrakkarFolder(excludeFile: URL) async throws -> ExcludedDrakkarFolder {
        await disk.excludedDrakkarFolder(excludeFile: excludeFile)
    }

    func edit(_ edit: ExcludeEdit, excludeFile: URL) async throws {
        guard case .drakkarFolder = edit else { return try await disk.edit(edit, excludeFile: excludeFile) }
        let gate = gate(of: edit)
        edits.withLock { _ = $0.waiting.insert(edit) }
        await gate.wait()
        edits.withLock { _ = $0.waiting.remove(edit) }
        throw WorkspaceFilesError.writeFailed(path: excludeFile.path(percentEncoded: false), reason: "held")
    }

    func copyMatches(_ patterns: [String], in project: URL) async throws -> [String: CopyMatch] {
        let held = matches.withLock { state -> String? in
            guard let pattern = state.pattern, patterns.contains(pattern) else { return nil }
            state = (nil, true)
            return pattern
        }
        var found = await disk.copyMatches(patterns, in: project)
        if let held {
            await matchGate.wait()
            found[held] = .notFound
        }
        return found
    }

    func drakkarFolderFiles(in project: URL) async throws -> [String] {
        await disk.drakkarFolderFiles(in: project)
    }

    func notCopied(in project: URL, copy: [String]) async throws -> [NotCopiedEntry] {
        await disk.notCopied(in: project, copy: copy)
    }

    func visibleToGit(_ paths: [String], in project: URL) async throws -> Set<String> {
        await disk.visibleToGit(paths, in: project)
    }
}

@MainActor
@Suite("Workspace settings: the form's reads and writes", .hangGuard)
struct WorkspaceSettingsFormTests {
    @Test("Kept local, then Committed, whose writes fail one after the other show what info/exclude says")
    func failedSharingWrites() async throws {
        let folder = try TempFolder()
        let held = HeldSettings()
        let project = await Harness(root: folder.url, workspaceSettings: held).open()
        let form = WorkspaceSettingsForm(project: project)
        await form.firstRead()
        #expect(form.sharing == .committed)

        let keptLocal = form.setSharing(.keptLocal)
        let committed = form.setSharing(.committed)
        #expect(form.sharing == .committed)
        #expect(await eventually { held.isWaiting(.drakkarFolder(excluded: true)) })
        held.fail(.drakkarFolder(excluded: true))
        #expect(await eventually { held.isWaiting(.drakkarFolder(excluded: false)) })
        held.fail(.drakkarFolder(excluded: false))
        await keptLocal?.value
        await committed?.value

        #expect(form.sharing == .committed)
        #expect(await project.settings.workspaceFileSharing() == .committed)
    }

    @Test("A read while a pick is written leaves the pick shown; the pick's failed write then shows what was read")
    func readDuringSharingWrite() async throws {
        let folder = try TempFolder()
        _ = try folder.write(#"{"setup": "true"}"#, to: ".drakkar/workspace/workspace.json")
        let held = HeldSettings()
        let project = await Harness(root: folder.url, workspaceSettings: held).open()
        let form = WorkspaceSettingsForm(project: project)
        await form.firstRead()
        #expect(form.isFromRepository)
        #expect(form.sharing == .committed)

        let keptLocal = form.setSharing(.keptLocal)
        #expect(await eventually { held.isWaiting(.drakkarFolder(excluded: true)) })
        await form.reloadFromFile().value
        #expect(form.sharing == .keptLocal)
        held.fail(.drakkarFolder(excluded: true))
        await keptLocal?.value
        #expect(form.sharing == .committed)
    }

    @Test("What waits for the first read runs once, after it, with the suggestions there; later it runs at once")
    func onceRead() async throws {
        let folder = try TempFolder()
        _ = try folder.write("notes", to: "CLAUDE.md")
        let held = HeldSettings()
        let project = await Harness(root: folder.url, workspaceSettings: held).open()
        let preset = try #require(project.agents.presets.first?.path)
        held.holdMatches(of: preset)
        let form = WorkspaceSettingsForm(project: project)
        #expect(await eventually { held.holdsMatches })

        var ran: [String] = []
        form.onceRead { ran.append("first, \(form.disk.facts.presets.isEmpty ? "unread" : "read")") }
        form.onceRead { ran.append("second, \(form.disk.facts.presets.isEmpty ? "unread" : "read")") }
        #expect(ran.isEmpty && !form.hasRead)

        held.releaseMatches()
        await form.firstRead()
        #expect(ran == ["second, read"])
        form.onceRead { ran.append("later") }
        #expect(ran == ["second, read", "later"])
    }

    @Test("A read of what the copy list finds that ends after a later one is dropped: the later read has the last word")
    func latestFactsRead() async throws {
        let folder = try TempFolder()
        let one = try folder.write("one\n", to: "one.md")
        let two = try folder.write("two\n", to: "two.md")
        let held = HeldSettings()
        let project = await Harness(root: folder.url, workspaceSettings: held).open()
        let form = WorkspaceSettingsForm(project: project)
        await form.firstRead()

        held.holdMatches(of: "/one.md")
        let first = form.addCopy([one])
        #expect(await eventually { held.holdsMatches })
        await form.addCopy([two])?.value
        #expect(form.disk.match("/one.md") == .file)
        #expect(form.disk.match("/two.md") == .file)

        held.releaseMatches()
        await first?.value
        #expect(form.disk.match("/one.md") == .file)
    }
}
