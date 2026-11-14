import Darwin
import DrakkarHost
import DrakkarHostDarwin
import DrakkarTestSupport
import Foundation
import Testing

/// The copy of a workspace's files on the Mac (`copyfile`): what the engine's shared copy tests do not reach, as
/// clones, extended attributes, links out of the folder and files the copy cannot read.
@Suite("Darwin copy")
struct DarwinCopyTests {
    private let platform = DarwinPlatform(processes: TestProcesses())

    /// The bytes of `path` no other file shares: 0 for a clone, `nil` where the disk does not tell.
    private static func privateSize(_ path: String) -> Int64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 64)
        let result = buffer.withUnsafeMutableBytes { bytes in
            getattrlist(path, &list, bytes.baseAddress, bytes.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        }
        guard result == 0 else { return nil }
        // A length, then the attribute.
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }

    /// The folder's path with its trailing `/`.
    private static func root(_ temp: TempFolder) -> String {
        let path = temp.url.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }

    private static func mode(_ path: String) -> mode_t {
        var info = stat()
        lstat(path, &info)
        return info.st_mode & 0o7777
    }

    private static func attribute(_ name: String, of path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = getxattr(path, name, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        return count < 0 ? nil : String(bytes: buffer.prefix(count), encoding: .utf8)
    }

    /// Copies `source` to `destination`, telling every event.
    private func copy(
        _ source: String,
        to destination: String,
        answer: (FileCopyEvent) -> FileCopyStep = { _ in .proceed }
    ) -> (failure: Int32?, events: [FileCopyEvent]) {
        var events: [FileCopyEvent] = []
        let failure = platform.copy(source, to: destination) { event in
            events.append(event)
            return answer(event)
        }
        return (failure, events)
    }

    @Test("A file, and each file of a folder, is a clone on APFS: the copy takes no room of its own")
    func clones() throws {
        let temp = try TempFolder()
        let bytes = String(repeating: "0123456789abcdef", count: 1 << 16)
        let file = try temp.write(bytes, to: "source/big.bin").path(percentEncoded: false)
        try #require(Self.privateSize(file) != nil, "the temporary folder is not on APFS")
        let root = Self.root(temp)
        #expect(copy(file, to: root + "big-copy.bin").failure == nil)
        #expect(copy(root + "source", to: root + "folder-copy").failure == nil)
        for copied in [root + "big-copy.bin", root + "folder-copy/big.bin"] {
            #expect(try String(contentsOfFile: copied, encoding: .utf8) == bytes)
            #expect(Self.privateSize(copied) == 0, "\(copied)")
        }
    }

    @Test("Modes, extended attributes and links come over; a link to a folder outside stays a link, not its files")
    func keepsWhatTheFileIs() throws {
        let temp = try TempFolder()
        let root = Self.root(temp)
        let file = try temp.write("secret\n", to: "source/inner/key.txt").path(percentEncoded: false)
        try temp.write("outside\n", to: "outside/data.txt")
        chmod(file, 0o640)
        chmod(root + "source/inner", 0o700)
        #expect(setxattr(file, "dev.drakkar.note", "kept", 4, 0, 0) == 0)
        try FileManager.default.createSymbolicLink(atPath: root + "source/out", withDestinationPath: "../outside")
        try FileManager.default.createSymbolicLink(atPath: root + "source/gone", withDestinationPath: "missing")
        let (failure, events) = copy(root + "source", to: root + "copy")
        #expect(failure == nil)
        #expect(Self.mode(root + "copy/inner/key.txt") == 0o640)
        #expect(Self.mode(root + "copy/inner") == 0o700)
        #expect(Self.attribute("dev.drakkar.note", of: root + "copy/inner/key.txt") == "kept")
        let files = FileManager.default
        #expect(try files.destinationOfSymbolicLink(atPath: root + "copy/out") == "../outside")
        #expect(try files.destinationOfSymbolicLink(atPath: root + "copy/gone") == "missing")
        #expect(
            !events.contains { event in
                if case .copied(let path, _) = event { path.contains("data.txt") } else { false }
            }
        )
        #expect(!events.contains { if case .failed = $0 { true } else { false } })
    }

    @Test("A link copied by itself comes over as the link, even one that points nowhere")
    func link() throws {
        let temp = try TempFolder()
        let root = Self.root(temp)
        try FileManager.default.createSymbolicLink(atPath: root + "link", withDestinationPath: "missing")
        #expect(copy(root + "link", to: root + "copy").failure == nil)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root + "copy") == "missing")
    }

    @Test("A file and a folder the copy cannot read are told and left out; the rest of the folder comes over")
    func unreadable() throws {
        let temp = try TempFolder()
        let root = Self.root(temp)
        try temp.write("a\n", to: "source/a.txt")
        try temp.write("locked\n", to: "source/locked.txt")
        try temp.write("in\n", to: "source/closed/in.txt")
        try temp.write("z\n", to: "source/z/last.txt")
        chmod(root + "source/locked.txt", 0)
        chmod(root + "source/closed", 0)
        defer { chmod(root + "source/closed", 0o755) }
        let (failure, events) = copy(root + "source", to: root + "copy") { event in
            if case .failed = event { return .skip }
            return .proceed
        }
        #expect(failure == nil)
        let failed = events.compactMap { event -> String? in
            if case .failed(let path, let error) = event, error != 0 { return path }
            return nil
        }
        #expect(failed.contains(root + "source/locked.txt"), "\(events)")
        #expect(failed.contains { $0.hasPrefix(root + "source/closed") }, "\(events)")
        let files = FileManager.default
        #expect(try String(contentsOfFile: root + "copy/a.txt", encoding: .utf8) == "a\n")
        #expect(try String(contentsOfFile: root + "copy/z/last.txt", encoding: .utf8) == "z\n")
        #expect(!files.fileExists(atPath: root + "copy/closed/in.txt"))
    }

    @Test("A stop answered to a failure stops the copy with ECANCELED")
    func stopOnFailure() throws {
        let temp = try TempFolder()
        let root = Self.root(temp)
        try temp.write("locked\n", to: "source/locked.txt")
        chmod(root + "source/locked.txt", 0)
        let (failure, _) = copy(root + "source", to: root + "copy") { event in
            if case .failed = event { return .stop }
            return .proceed
        }
        #expect(failure == ECANCELED)
    }

    /// `copyfile` alone would copy the folder into the one there, as `cp -R` does, and call it done.
    @Test("A folder copied onto one that exists stops with EEXIST and leaves what is there untouched")
    func existingFolder() throws {
        let temp = try TempFolder()
        let root = Self.root(temp)
        try temp.write("new\n", to: "source/a.txt")
        try temp.write("new\n", to: "source/b.txt")
        try temp.write("mine\n", to: "copy/a.txt")
        #expect(copy(root + "source", to: root + "copy").failure == EEXIST)
        #expect(try String(contentsOfFile: root + "copy/a.txt", encoding: .utf8) == "mine\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root + "copy") == ["a.txt"])
    }

    @Test("A skipped folder leaves nothing behind when the paths end with a slash")
    func skipWithTrailingSlash() throws {
        let temp = try TempFolder()
        let root = Self.root(temp)
        try temp.write("x\n", to: "source/nested/file")
        try temp.write("a\n", to: "source/a.txt")
        let (failure, _) = copy(root + "source/", to: root + "copy/") { event in
            if case .folder(let path) = event, path.hasSuffix("nested") { return .skip }
            return .proceed
        }
        #expect(failure == nil)
        #expect(FileManager.default.fileExists(atPath: root + "copy/a.txt"))
        #expect(!FileManager.default.fileExists(atPath: root + "copy/nested"))
    }
}
