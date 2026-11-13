import Foundation
import Glibc
import Testing

@testable import DrakkarHostLinux

/// The trash of a Linux host, as the FreeDesktop.org Trash specification lays it out.
struct FreedesktopTrashTests {
    let home: URL
    let trash: FreedesktopTrash

    init() throws {
        home = FileManager.default.temporaryDirectory.appending(path: "trash-home-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appending(path: "project"), withIntermediateDirectories: true)
        trash = FreedesktopTrash(environment: ["HOME": home.path])
    }

    func item(_ name: String, holding text: String = "x") throws -> URL {
        let item = home.appending(path: "project/\(name)")
        try Data(text.utf8).write(to: item)
        return item
    }

    @Test func itemOfTheHomeVolumeGoesToTheHomeTrashWithWhereItWas() throws {
        let item = try item("notes 1.txt", holding: "kept")
        let place = try trash.trash(item.path)
        let files = home.appending(path: ".local/share/Trash/files")
        #expect(place == files.appending(path: "notes 1.txt").path)
        #expect(!FileManager.default.fileExists(atPath: item.path))
        #expect(try String(contentsOf: files.appending(path: "notes 1.txt"), encoding: .utf8) == "kept")
        let info = try String(
            contentsOf: home.appending(path: ".local/share/Trash/info/notes 1.txt.trashinfo"),
            encoding: .utf8
        )
        let lines = info.split(separator: "\n")
        #expect(lines.first == "[Trash Info]")
        #expect(lines.contains { $0 == "Path=\(FreedesktopTrash.escaped(item.path))" })
        #expect(FreedesktopTrash.escaped(item.path).hasSuffix("/notes%201.txt"))
        let date = try #require(lines.first { $0.hasPrefix("DeletionDate=") })
        #expect(date.count == "DeletionDate=2026-11-09T10:00:00".count)
    }

    @Test func secondItemOfTheSameNameTakesAnotherName() throws {
        try trash.trash(try item("notes.txt", holding: "first").path)
        try trash.trash(try item("notes.txt", holding: "second").path)
        let files = home.appending(path: ".local/share/Trash/files")
        #expect(try String(contentsOf: files.appending(path: "notes.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: files.appending(path: "notes.2.txt"), encoding: .utf8) == "second")
        #expect(
            FileManager.default.fileExists(
                atPath: home.appending(path: ".local/share/Trash/info/notes.2.txt.trashinfo").path
            )
        )
    }

    @Test func folderGoesWhole() throws {
        let folder = home.appending(path: "project/build")
        try FileManager.default.createDirectory(at: folder.appending(path: "out"), withIntermediateDirectories: true)
        try trash.trash(folder.path + "/")
        #expect(FileManager.default.fileExists(atPath: home.appending(path: ".local/share/Trash/files/build/out").path))
    }

    /// `/dev/shm`, a volume of its own in a container, beside a home in `/tmp`.
    static var otherVolume: String? {
        var shm = stat()
        var temporary = stat()
        guard stat("/dev/shm", &shm) == 0, stat(NSTemporaryDirectory(), &temporary) == 0,
            shm.st_dev != temporary.st_dev, access("/dev/shm", W_OK) == 0
        else { return nil }
        return "/dev/shm"
    }

    @Test(.enabled(if: otherVolume != nil))
    func itemOfAnotherVolumeGoesToThatVolumesTrash() throws {
        let volume = try #require(Self.otherVolume)
        let folder = "\(volume)/trash-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let name = "data-\(UUID().uuidString).bin"
        let item = folder + "/" + name
        try Data("x".utf8).write(to: URL(filePath: item))
        try trash.trash(item)
        let volumeTrash = "\(volume)/.Trash-\(getuid())"
        defer {
            try? FileManager.default.removeItem(atPath: "\(volumeTrash)/files/\(name)")
            try? FileManager.default.removeItem(atPath: "\(volumeTrash)/info/\(name).trashinfo")
        }
        #expect(FileManager.default.fileExists(atPath: "\(volumeTrash)/files/\(name)"))
        let info = try String(contentsOfFile: "\(volumeTrash)/info/\(name).trashinfo", encoding: .utf8)
        // A volume's trash keeps the path from the volume's top.
        #expect(info.contains("Path=\(FreedesktopTrash.escaped(String(item.dropFirst(volume.count + 1))))\n"))
        #expect(!FileManager.default.fileExists(atPath: home.appending(path: ".local/share/Trash/files/\(name)").path))
    }

    @Test func volumeWhereNoTrashCanBeMadeKeepsTheItemAndSaysWhy() throws {
        // `/proc` takes no folder.
        do {
            try trash.trash("/proc/version")
            Issue.record("/proc/version went to a trash")
        } catch {
            #expect(error.description.contains("has no trash"))
        }
        #expect(FileManager.default.fileExists(atPath: "/proc/version"))
    }

    @Test func numberedNameKeepsTheExtension() {
        #expect(FreedesktopTrash.numbered("notes.txt", 2) == "notes.2.txt")
        #expect(FreedesktopTrash.numbered("build", 3) == "build.3")
        #expect(FreedesktopTrash.numbered(".env", 2) == ".env.2")
    }
}
