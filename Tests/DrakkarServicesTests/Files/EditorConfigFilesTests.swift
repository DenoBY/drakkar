import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("EditorConfig files", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct EditorConfigFilesTests {
    let files = DiskFiles(runner: TempRepository.appRunner)

    @Test("The search goes up from the file; a nearer file wins, and the far one fills in the rest")
    func nearerWins() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".editorconfig", "root = true\n[*]\nindent_size = 8\nend_of_line = crlf\n")
        try folder.write("src/.editorconfig", "[*]\nindent_size = 2\n")
        try folder.write("src/deep/a.py", "")
        let settings = await files.editorConfig(for: folder.url.appending(path: "src/deep/a.py"))
        #expect(settings.indentSize == 2)
        #expect(settings.endOfLine == .crlf)
    }

    @Test("root = true stops the search")
    func rootStops() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".editorconfig", "root = true\n[*]\nend_of_line = crlf\n")
        try folder.write("src/.editorconfig", "root = true\n[*]\nindent_size = 2\n")
        try folder.write("src/a.py", "")
        let settings = await files.editorConfig(for: folder.url.appending(path: "src/a.py"))
        #expect(settings.indentSize == 2)
        #expect(settings.endOfLine == nil)
    }

    @Test("A mask in a file above sees the path from its own folder")
    func maskFromItsFolder() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".editorconfig", "root = true\n[src/*.py]\nindent_size = 2\n[*.go]\nindent_style = tab\n")
        try folder.write("src/a.py", "")
        try folder.write("a.py", "")
        try folder.write("src/deep/b.go", "")
        #expect(await files.editorConfig(for: folder.url.appending(path: "src/a.py")).indentSize == 2)
        #expect(await files.editorConfig(for: folder.url.appending(path: "a.py")).indentSize == nil)
        #expect(await files.editorConfig(for: folder.url.appending(path: "src/deep/b.go")).indentStyle == .tab)
    }

    @Test("unset in a nearer file takes back what a far one says")
    func unset() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".editorconfig", "root = true\n[*]\ninsert_final_newline = true\n")
        try folder.write("src/.editorconfig", "[*]\ninsert_final_newline = unset\n")
        try folder.write("src/a.py", "")
        #expect(await files.editorConfig(for: folder.url.appending(path: "src/a.py")).insertsFinalNewline == nil)
    }

    @Test("A file too large or a folder of that name counts as absent, and the search goes on")
    func unreadable() async throws {
        let folder = try await TempRepository(initialise: false)
        try folder.write(".editorconfig", "root = true\n[*]\nindent_size = 2\n")
        try folder.write("a/.editorconfig", String(repeating: "#", count: EditorConfigFile.largestRead + 1))
        try folder.write("a/f.py", "")
        try folder.write("b/.editorconfig/x", "")
        try folder.write("b/f.py", "")
        #expect(await files.editorConfig(for: folder.url.appending(path: "a/f.py")).indentSize == 2)
        #expect(await files.editorConfig(for: folder.url.appending(path: "b/f.py")).indentSize == 2)
    }
}
