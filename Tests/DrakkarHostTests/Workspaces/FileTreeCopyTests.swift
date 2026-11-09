import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// The copy of files a new workspace takes: by plain reads and writes, as a Linux host copies, and by the platform of
/// this system, which tell the same.
@Suite("File tree copy")
struct FileTreeCopyTests {
    /// The copies tested: plain reads and writes, and the platform's own.
    static let copies: [String] = ["plain", "platform"]

    private func copy(
        _ kind: String,
        _ source: URL,
        to destination: URL,
        event: (FileCopyEvent) -> FileCopyStep
    ) -> Int32? {
        let from = Self.path(source)
        let to = Self.path(destination)
        switch kind {
        case "plain": return FileTreeCopy.copy(from, to: to, event: event)
        default: return InProcessHost.systemPlatform.copy(from, to: to, event: event)
        }
    }

    /// The path without a trailing `/`, as the copier names what it copies.
    static func path(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// A folder with a file, an executable, a link and a nested repository's folder.
    private func tree() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-copy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = root.appending(path: "source", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: source.appending(path: "nested/.git"), withIntermediateDirectories: true)
        try files.createDirectory(at: source.appending(path: "inner"), withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: source.appending(path: "a.txt"))
        try Data("#!/bin/sh\n".utf8).write(to: source.appending(path: "inner/run.sh"))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.appending(path: "inner/run.sh").path)
        try files.createSymbolicLink(atPath: source.appending(path: "link").path, withDestinationPath: "a.txt")
        try Data("x\n".utf8).write(to: source.appending(path: "nested/file"))
        return root
    }

    @Test("A folder comes over with its files, modes and links; a folder the event skips stays out", arguments: copies)
    func folder(kind: String) throws {
        let root = try tree()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source", directoryHint: .isDirectory)
        let destination = root.appending(path: "copy", directoryHint: .isDirectory)
        var copied: [String: Int64] = [:]
        var folders: [String] = []
        let failure = copy(kind, source, to: destination) { event in
            switch event {
            case .folder(let path):
                folders.append(String(path.dropFirst(Self.path(source).count + 1)))
                return path.hasSuffix("/nested") ? .skip : .proceed
            case .copied(let path, let bytes):
                copied[String(path.dropFirst(Self.path(source).count + 1))] = bytes
                return .proceed
            case .failed:
                return .skip
            }
        }
        #expect(failure == nil)
        #expect(copied["a.txt"] == 4)
        #expect(copied["inner/run.sh"] == 10)
        #expect(copied.keys.contains("link") || kind == "platform")
        #expect(folders.contains("nested"))
        let files = FileManager.default
        #expect(try String(contentsOf: destination.appending(path: "a.txt"), encoding: .utf8) == "one\n")
        #expect(try files.destinationOfSymbolicLink(atPath: destination.appending(path: "link").path) == "a.txt")
        let mode = try files.attributesOfItem(atPath: destination.appending(path: "inner/run.sh").path)[
            .posixPermissions
        ]
        #expect((mode as? NSNumber)?.intValue == 0o755)
        // Nothing of the skipped folder is left, not even an empty one.
        #expect(!files.fileExists(atPath: destination.appending(path: "nested").path))
    }

    @Test("A file comes over and is told with its size; a destination that exists stops it", arguments: copies)
    func file(kind: String) throws {
        let root = try tree()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source/a.txt")
        let destination = root.appending(path: "a.txt")
        var told: [FileCopyEvent] = []
        #expect(
            copy(kind, source, to: destination) {
                told.append($0); return .proceed
            } == nil
        )
        #expect(told == [.copied(path: Self.path(source), bytes: 4)])
        #expect(copy(kind, source, to: destination) { _ in .proceed } == EEXIST)
    }

    @Test("A stop answer stops the copy with ECANCELED", arguments: copies)
    func stop(kind: String) throws {
        let root = try tree()
        defer { try? FileManager.default.removeItem(at: root) }
        let failure = copy(kind, root.appending(path: "source"), to: root.appending(path: "copy")) { event in
            if case .copied = event { return .stop }
            return .proceed
        }
        #expect(failure == ECANCELED)
    }
}
