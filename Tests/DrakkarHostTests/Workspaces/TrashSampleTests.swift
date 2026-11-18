import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// The host writes and reads the trash and its ledger byte for byte as the app did.
@Suite("Trash samples")
struct TrashSampleTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-trash-samples-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// `folder`'s path without its trailing `/`, as the samples' `$ROOT` stands for it.
    private func root(_ folder: URL) -> String {
        String(folder.path(percentEncoded: false).dropLast())
    }

    @Test("A teardown kept and then forgotten writes the ledger the app wrote, and one the app kept still holds")
    func ledger() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: TrashTeardownLedger.fileName)
        let record = TrashSamples.record(root: TrashSamples.ledgerRoot)

        let ledger = TrashTeardownLedger(file: file, log: DrakkarLog.silent)
        ledger.keep(record)
        #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == TrashSamples.ledgerKept)
        var mode = stat()
        #expect(stat(file.path(percentEncoded: false), &mode) == 0 && mode.st_mode & 0o777 == 0o600)
        ledger.forget(record)
        #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == TrashSamples.ledgerForgot)

        // The SEC-4 digest is the app's: a teardown it readied runs at the host's purge, and no other.
        try Data(TrashSamples.ledgerKept.utf8).write(to: file)
        let read = TrashTeardownLedger(file: file, log: DrakkarLog.silent)
        #expect(read.holds(record))
        var changed = record
        changed.teardown?.command = "rm -rf ~"
        #expect(!read.holds(changed))
    }

    @Test("A worktree put in the trash writes the record, the mark and the entry the app wrote, and reads back")
    func put() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = TrashSamples.record(root: root(folder))
        try FileManager.default.createDirectory(at: record.original, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: record.gitdir, withIntermediateDirectories: true)
        try Data("x\n".utf8).write(to: record.original.appending(path: "file.txt"))

        try WorktreeTrash().put(record, log: DrakkarLog.silent)
        let substituted = { (text: String) in text.replacingOccurrences(of: self.root(folder), with: "$ROOT") }
        #expect(substituted(try String(contentsOf: record.recordFile, encoding: .utf8)) == TrashSamples.recordPut)
        let mark = record.gitdir.appending(path: TrashedWorktree.markFileName)
        #expect(substituted(try String(contentsOf: mark, encoding: .utf8)) == TrashSamples.mark)
        let tree = try FileManager.default.subpathsOfDirectory(atPath: record.trashFolder).sorted()
        #expect(tree == TrashSamples.trashTree)
        #expect(WorktreeTrash.isMarked(record))
        #expect(WorktreeTrash.records(in: URL(filePath: record.trashFolder)) == [record])
    }

    @Test("A record the app wrote reads as it was, and its failed teardown is saved as the app saved it")
    func readAndSave() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let record = TrashSamples.record(root: root(folder))
        try FileManager.default.createDirectory(
            at: URL(filePath: record.trashFolder),
            withIntermediateDirectories: true
        )
        try Data(TrashSamples.recordPut.replacingOccurrences(of: "$ROOT", with: root(folder)).utf8)
            .write(to: record.recordFile)
        #expect(WorktreeTrash.reread(record) == record)

        var failed = record
        failed.failedTeardown = TrashSamples.failedTeardown
        try WorktreeTrash.save(failed)
        let expected = TrashSamples.recordFailed.replacingOccurrences(of: TrashSamples.ledgerRoot, with: root(folder))
        #expect(String(bytes: try Data(contentsOf: record.recordFile), encoding: .utf8) == expected)
    }
}
