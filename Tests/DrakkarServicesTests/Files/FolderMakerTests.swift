import Foundation
import Testing

@testable import DrakkarServices

/// The folders Drakkar makes for itself.
@Suite("Folder maker")
struct FolderMakerTests {
    @Test("It makes a folder with what leads to it, and leaves one already there")
    func makes() throws {
        let root = try TempFolder()
        let folder = root.url.appending(path: "a/b", directoryHint: .isDirectory)
        try FolderMaker().make(at: folder)
        #expect(SystemFileProbe().kind(of: folder) == .folder)
        let inside = folder.appending(path: "kept.txt")
        try Data("kept".utf8).write(to: inside)
        try FolderMaker().make(at: folder)
        #expect(SystemFileProbe().kind(of: inside) == .file)
    }

    @Test("A file in the way is an error")
    func fileInTheWay() throws {
        let root = try TempFolder()
        let file = root.url.appending(path: "taken")
        try Data("file".utf8).write(to: file)
        #expect(throws: (any Error).self) { try FolderMaker().make(at: file) }
        #expect(SystemFileProbe().kind(of: file) == .file)
    }
}
