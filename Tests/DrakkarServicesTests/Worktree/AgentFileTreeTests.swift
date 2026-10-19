import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

/// Agent files are read one by one: a file or folder that cannot be read is named, never taken as
/// missing, and the others are still read.
@Suite("Agent file tree", .enabled(if: getuid() != 0, "root reads files whatever their permissions"))
struct AgentFileTreeTests {
    static let set = AgentFileSet.claude

    static func read(_ folder: TempFolder) throws -> AgentFileTree.Scan {
        try AgentFileTree.read(folder.url, roots: set.roots, set: set)
    }

    static func scan(_ folder: TempFolder) throws -> [String: AgentFileState] {
        try AgentFileTree.scan(folder.url, roots: set.roots, set: set)
    }

    /// Runs `body` with `path` inside `folder` at `mode`, then gives it back the permissions it had,
    /// so the folder can be deleted.
    static func with(
        _ mode: mode_t,
        at path: String,
        in folder: TempFolder,
        _ body: () throws -> Void
    ) throws {
        let full = folder.url.appending(path: path).path(percentEncoded: false)
        var info = stat()
        try #require(lstat(full, &info) == 0)
        try #require(chmod(full, mode) == 0)
        defer { chmod(full, info.st_mode & 0o7777) }
        try body()
    }

    @Test("A file that cannot be read is named with the reason; the one beside it is read")
    func unreadableFile() throws {
        let folder = try TempFolder()
        try folder.write("locked\n", to: ".claude/agents/locked.md")
        try folder.write("open\n", to: ".claude/agents/open.md")
        try Self.with(0, at: ".claude/agents/locked.md", in: folder) {
            let scan = try Self.read(folder)
            #expect(Array(scan.unreadable.keys) == [".claude/agents/locked.md"])
            #expect(scan.unreadable[".claude/agents/locked.md"]?.isEmpty == false)
            #expect(Array(scan.found.keys) == [".claude/agents/open.md"])
            #expect(throws: AgentFileTree.Failure.self) { try Self.scan(folder) }
        }
        #expect(try Self.scan(folder).count == 2)
    }

    @Test("A folder that cannot be listed is named whole, and nothing inside it is read")
    func unlistableFolder() throws {
        let folder = try TempFolder()
        try folder.write("skill\n", to: ".claude/skills/build/SKILL.md")
        try folder.write("open\n", to: ".claude/agents/open.md")
        try Self.with(0, at: ".claude/skills/build", in: folder) {
            let scan = try Self.read(folder)
            #expect(Array(scan.unreadable.keys) == [".claude/skills/build"])
            #expect(Array(scan.found.keys) == [".claude/agents/open.md"])
            #expect(throws: AgentFileTree.Failure.self) { try Self.scan(folder) }
        }
    }

    @Test("Files in a folder that lists but cannot be entered are unreadable, not missing")
    func unenterableFolder() throws {
        let folder = try TempFolder()
        let inside = [".claude/skills/build/SKILL.md", ".claude/skills/build/notes.md"]
        for path in inside {
            try folder.write("skill\n", to: path)
        }
        try folder.write("open\n", to: ".claude/agents/open.md")
        try Self.with(0o644, at: ".claude/skills/build", in: folder) {
            let scan = try Self.read(folder)
            #expect(!scan.unreadable.isEmpty)
            for path in inside {
                #expect(AgentFilePaths.isUnder(path, anyOf: scan.unreadable.keys))
            }
            #expect(Array(scan.found.keys) == [".claude/agents/open.md"])
            #expect(throws: AgentFileTree.Failure.self) { try Self.scan(folder) }
        }
    }

    @Test("A write that expects no file refuses one that appeared unreadable and leaves it as it is")
    func putRefusesUnreadable() throws {
        let folder = try TempFolder()
        let path = ".claude/agents/locked.md"
        let file = try folder.write("locked\n", to: path)
        try Self.with(0, at: path, in: folder) {
            let content = AgentFileTree.Content.data(Data("new\n".utf8), mode: 0o644)
            for content in [content, .absent] {
                #expect(throws: AgentFileTree.Failure.changedMeanwhile) {
                    try AgentFileTree.put(content, at: path, in: folder.url, expecting: .state(nil))
                }
            }
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "locked\n")
    }

    @Test("One path reads only when it and every folder above it do; one that is not there reads")
    func isReadable() throws {
        let folder = try TempFolder()
        try folder.write("skill\n", to: ".claude/skills/build/SKILL.md")
        try folder.write("open\n", to: ".claude/agents/open.md")
        #expect(AgentFileTree.isReadable(".claude/skills/build/SKILL.md", in: folder.url))
        #expect(AgentFileTree.isReadable(".claude/agents/missing.md", in: folder.url))
        try Self.with(0, at: ".claude/agents/open.md", in: folder) {
            #expect(!AgentFileTree.isReadable(".claude/agents/open.md", in: folder.url))
        }
        for mode: mode_t in [0, 0o644, 0o311] {
            try Self.with(mode, at: ".claude/skills/build", in: folder) {
                #expect(!AgentFileTree.isReadable(".claude/skills/build/SKILL.md", in: folder.url))
                #expect(!AgentFileTree.isReadable(".claude/skills/build/missing.md", in: folder.url))
            }
        }
    }
}
