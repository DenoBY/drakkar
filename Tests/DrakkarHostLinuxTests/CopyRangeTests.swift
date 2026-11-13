import DrakkarHost
import Foundation
import Glibc
import Testing

@testable import DrakkarHostLinux

/// The bytes of a file a Linux host copies: by `copy_file_range`, from the offsets it is given.
struct CopyRangeTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "copy-range-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Bytes no two mebibytes of which are the same, larger than one read of the plain copy.
    static let bytes = Data((0..<(5 << 20) + 17).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 20) })

    func open(_ name: String, _ flags: Int32) -> Int32 {
        Glibc.open(folder.appending(path: name).path, flags, 0o600)
    }

    @Test func aFileComesOverWhole() throws {
        try Self.bytes.write(to: folder.appending(path: "source"))
        let source = open("source", O_RDONLY)
        let destination = open("copy", O_WRONLY | O_CREAT | O_EXCL)
        defer {
            close(source)
            close(destination)
        }
        #expect(LinuxPlatform.copyRange(source, destination) == nil)
        #expect(try Data(contentsOf: folder.appending(path: "copy")) == Self.bytes)
    }

    @Test func copyGoesOnFromTheOffsetsItIsGiven() throws {
        try Self.bytes.write(to: folder.appending(path: "source"))
        let source = open("source", O_RDONLY)
        let destination = open("copy", O_WRONLY | O_CREAT | O_EXCL)
        defer {
            close(source)
            close(destination)
        }
        // The first mebibyte by hand, as a copy that stopped partway leaves both offsets: the rest follows from them.
        var first = [UInt8](repeating: 0, count: 1 << 20)
        #expect(read(source, &first, first.count) == first.count)
        #expect(write(destination, first, first.count) == first.count)
        #expect(LinuxPlatform.copyRange(source, destination) == nil)
        #expect(try Data(contentsOf: folder.appending(path: "copy")) == Self.bytes)
    }

    @Test func folderTreeComesOverByThePlatform() throws {
        let source = folder.appending(path: "tree")
        try FileManager.default.createDirectory(at: source.appending(path: "inner"), withIntermediateDirectories: true)
        try Self.bytes.write(to: source.appending(path: "inner/data.bin"))
        let copied = LinuxPlatform(logFile: nil, process: "test").copy(
            source.path,
            to: folder.appending(path: "tree-copy").path,
            event: { _ in .proceed }
        )
        #expect(copied == nil)
        #expect(try Data(contentsOf: folder.appending(path: "tree-copy/inner/data.bin")) == Self.bytes)
    }
}
