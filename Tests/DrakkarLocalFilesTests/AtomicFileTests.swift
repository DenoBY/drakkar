import DrakkarLocalFiles
import DrakkarTestSupport
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

struct AtomicFileTests {
    private static func entries(of folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }

    private static func mode(of file: URL) -> mode_t? {
        var info = stat()
        guard lstat(file.path(percentEncoded: false), &info) == 0 else { return nil }
        return info.st_mode & 0o7777
    }

    @Test("A new file holds the bytes, with nothing left beside it")
    func writesTheBytes() throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "state.json")

        try AtomicFile.write(Data("{\"a\":1}\n".utf8), to: file)

        #expect(try Data(contentsOf: file) == Data("{\"a\":1}\n".utf8))
        #expect(try Self.entries(of: temp.url) == ["state.json"])
    }

    @Test("An existing file is replaced whole: one opened before still reads the old bytes")
    func replacesTheFileWhole() throws {
        let temp = try TempFolder()
        let file = try temp.write("old", to: "state.json")
        let before = open(file.path(percentEncoded: false), O_RDONLY)
        defer { close(before) }

        try AtomicFile.write(Data("new".utf8), to: file)

        var old = [UInt8](repeating: 0, count: 8)
        let count = read(before, &old, old.count)
        #expect(Array(old.prefix(max(count, 0))) == Array("old".utf8))
        #expect(try Data(contentsOf: file) == Data("new".utf8))
        #expect(try Self.entries(of: temp.url) == ["state.json"])
    }

    @Test("The mode asked for is the file's, a new one or a replaced one", arguments: [mode_t(0o600), 0o755, 0o640])
    func keepsTheModeAskedFor(_ mode: mode_t) throws {
        let temp = try TempFolder()
        let new = temp.url.appending(path: "new.sh")
        let replaced = try temp.write("old", to: "replaced.sh")

        try AtomicFile.write(Data("echo".utf8), to: new, mode: mode)
        try AtomicFile.write(Data("echo".utf8), to: replaced, mode: mode)

        #expect(Self.mode(of: new) == mode)
        #expect(Self.mode(of: replaced) == mode)
    }

    @Test("Without a mode the replaced file's stays")
    func keepsTheReplacedFilesMode() throws {
        let temp = try TempFolder()
        let file = try temp.write("old", to: "settings.json")
        #expect(chmod(file.path(percentEncoded: false), 0o600) == 0)

        try AtomicFile.write(Data("new".utf8), to: file)

        #expect(Self.mode(of: file) == 0o600)
    }

    @Test("A link in the file's place is replaced, and what it points to is left alone")
    func replacesALinkNotItsTarget() throws {
        let temp = try TempFolder()
        let elsewhere = try temp.write("theirs", to: "elsewhere.json")
        let file = temp.url.appending(path: "state.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: elsewhere)

        try AtomicFile.write(Data("ours".utf8), to: file)

        var info = stat()
        #expect(lstat(file.path(percentEncoded: false), &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFREG)
        #expect(try Data(contentsOf: file) == Data("ours".utf8))
        #expect(try Data(contentsOf: elsewhere) == Data("theirs".utf8))
    }

    @Test("A missing folder fails the write with ENOENT and makes nothing")
    func missingFolderFails() throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "gone/state.json")

        #expect(throws: POSIXError(.ENOENT)) { try AtomicFile.write(Data("new".utf8), to: file) }
        #expect(try Self.entries(of: temp.url).isEmpty)
    }

    @Test("A write that fails after the temporary file was made leaves nothing behind")
    func failedRenameLeavesNoTemporaryFile() throws {
        let temp = try TempFolder()
        let folder = try temp.folder("state.json")
        try temp.write("kept", to: "state.json/inside")

        #expect(throws: POSIXError.self) { try AtomicFile.write(Data("new".utf8), to: folder) }
        #expect(try Self.entries(of: temp.url) == ["state.json"])
        #expect(try Self.entries(of: folder) == ["inside"])
    }

    @Test("A folder that can't be written fails the write and keeps the old file", .enabled(if: geteuid() != 0))
    func unwritableFolderFails() throws {
        let temp = try TempFolder()
        let folder = try temp.folder("locked")
        let file = try temp.write("old", to: "locked/state.json")
        #expect(chmod(folder.path(percentEncoded: false), 0o500) == 0)
        defer { chmod(folder.path(percentEncoded: false), 0o700) }

        #expect(throws: POSIXError(.EACCES)) { try AtomicFile.write(Data("new".utf8), to: file) }
        #expect(try Data(contentsOf: file) == Data("old".utf8))
        #expect(try Self.entries(of: folder) == ["state.json"])
    }

    @Test("An exclusive write leaves a file already there as it was")
    func exclusiveWriteKeepsTheFile() throws {
        let temp = try TempFolder()
        let file = try temp.write("old", to: "version.json")

        #expect(throws: POSIXError(.EEXIST)) { try AtomicFile.write(Data("new".utf8), to: file, exclusive: true) }
        #expect(try Data(contentsOf: file) == Data("old".utf8))
        #expect(try Self.entries(of: temp.url) == ["version.json"])
    }

    @Test("An exclusive write makes a file that is not there")
    func exclusiveWriteMakesTheFile() throws {
        let temp = try TempFolder()
        let file = temp.url.appending(path: "version.json")

        try AtomicFile.write(Data("new".utf8), to: file, exclusive: true)

        #expect(try Data(contentsOf: file) == Data("new".utf8))
        #expect(try Self.entries(of: temp.url) == ["version.json"])
    }

    @Test("The temporary file goes to the folder asked for and leaves it empty")
    func temporaryFolderIsLeftEmpty() throws {
        let temp = try TempFolder()
        let watched = try temp.folder("watched")
        let staging = try temp.folder("staging")
        let file = watched.appending(path: "automation.json")

        try AtomicFile.write(Data("new".utf8), to: file, temporaryFolder: staging)

        #expect(try Data(contentsOf: file) == Data("new".utf8))
        #expect(try Self.entries(of: staging).isEmpty)
        #expect(try Self.entries(of: watched) == ["automation.json"])
    }
}
