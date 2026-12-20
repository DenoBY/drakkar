import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The projects' workspace settings on the disk, with the edits that keep `.drakkar/workspace/` out of git held until
/// the test lets them go, failing.
private final class HeldSettings: WorkspaceSettingsStore {
    private let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)
    private let edits = Mutex<(gates: [ExcludeEdit: Latch], waiting: Set<ExcludeEdit>)>(([:], []))

    func isWaiting(_ edit: ExcludeEdit) -> Bool {
        edits.withLock { $0.waiting.contains(edit) }
    }

    /// Lets `edit` go, failing.
    func fail(_ edit: ExcludeEdit) {
        gate(of: edit).open()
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
        await disk.copyMatches(patterns, in: project)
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
        #expect(await project.workspaceFileSharing() == .committed)
    }
}
