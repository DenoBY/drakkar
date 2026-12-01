import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Testing

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

struct SSHLocalCopyTests {
    /// A caller's folder and the copies it asks for there.
    private struct Fixture {
        let temp: TempFolder
        let task: URL
        /// The task folder's path, without the last slash.
        let own: String

        init() throws {
            temp = try TempFolder()
            task = try temp.folder("task")
            own = String(task.path(percentEncoded: false).dropLast())
        }

        /// The copy of `local` in the task folder, checked as a call checks it.
        func transfer(_ tool: String, _ local: String) throws -> SSHFileTool.Transfer {
            try SSHFileTool.transfer(
                tool,
                in: ["remote_path": "agent.plist", "local_path": .string(local)],
                most: .seconds(600),
                folders: SSHLocalFolders(own: own, temporary: []),
                canonical: SSHLocalCopy.canonical
            ).get()
        }

        /// The names in `path` of the task folder: a part file left behind shows here.
        func names(in path: String) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: "\(own)/\(path)").sorted()
        }

        /// The text of `path` in the task folder.
        func text(of path: String) -> String? {
            FileManager.default.contents(atPath: "\(own)/\(path)")?.lossyUTF8
        }
    }

    /// Writes `text` to the open file `file`, as `ssh` writes a download.
    private static func put(_ text: String, into file: Int32) {
        _ = Data(text.utf8).withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
    }

    /// Reads the open file `file` to its end, as `ssh` reads an upload.
    private static func contents(of file: Int32) -> String {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = read(file, &buffer, buffer.count), count > 0 {
            data.append(contentsOf: buffer.prefix(count))
        }
        return data.lossyUTF8
    }

    /// The mode bits of `path`, not following a link.
    private static func mode(of path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & 0o777 : nil
    }

    @Test("A download makes missing folders, replaces the file whole and keeps the mode of the file it replaces")
    func downloads() async throws {
        let fixture = try Fixture()
        let old = try fixture.temp.write("old\n", to: "task/logs/app.log")
        #expect(chmod(old.path(percentEncoded: false), 0o600) == 0)
        let local = SSHLocalCopy(transfer: try fixture.transfer("download", "logs/app.log"))

        let copied = try await local.download(part: "p1") { file throws(SSHExecFailure) in
            Self.put("remote bytes\n", into: file)
            return ProcessResult(status: 0)
        }
        #expect(copied == SSHFileTool.Copied(result: ProcessResult(status: 0), bytes: 13))
        #expect(fixture.text(of: "logs/app.log") == "remote bytes\n")
        #expect(Self.mode(of: old.path(percentEncoded: false)) == 0o600)
        #expect(try fixture.names(in: "logs") == ["app.log"])

        let deep = SSHLocalCopy(transfer: try fixture.transfer("download", "new/deep/app.log"))
        _ = try await deep.download(part: "p2") { file throws(SSHExecFailure) in
            Self.put("fresh\n", into: file)
            return ProcessResult(status: 0)
        }
        #expect(fixture.text(of: "new/deep/app.log") == "fresh\n")
    }

    @Test("A download that fails or throws leaves the old file and no part file")
    func failedDownloads() async throws {
        let fixture = try Fixture()
        try fixture.temp.write("old\n", to: "task/app.log")
        let local = SSHLocalCopy(transfer: try fixture.transfer("download", "app.log"))

        let broken = try await local.download(part: "p1") { file throws(SSHExecFailure) in
            Self.put("rem", into: file)
            return ProcessResult(status: 255)
        }
        #expect(broken.bytes == 0 && broken.result.status == 255)
        let thrown = SSHExecFailure("The call was stopped.")
        await #expect(throws: thrown) {
            _ = try await local.download(part: "p2") { file throws(SSHExecFailure) in
                Self.put("rem", into: file)
                throw thrown
            }
        }
        #expect(fixture.text(of: "app.log") == "old\n")
        #expect(try fixture.names(in: "") == ["app.log"])

        _ = try fixture.temp.folder("task/logs")
        let folder = SSHLocalCopy(transfer: try fixture.transfer("download", "logs"))
        var ran = false
        await #expect(throws: SSHExecFailure.local("\(fixture.own)/logs is a folder: give the path of a file.")) {
            _ = try await folder.download(part: "p3") { _ throws(SSHExecFailure) in
                ran = true
                return ProcessResult(status: 0)
            }
        }
        #expect(!ran)
    }

    @Test("An upload gives ssh the open file and its size; what is not a file is refused before ssh runs")
    func uploads() async throws {
        let fixture = try Fixture()
        try fixture.temp.write("new settings\n", to: "task/app.conf")
        let local = SSHLocalCopy(transfer: try fixture.transfer("upload", "app.conf"))

        var seen: (text: String, size: Int)?
        let copied = try await local.upload { file, size throws(SSHExecFailure) in
            seen = (Self.contents(of: file), size)
            return ProcessResult(status: 0)
        }
        #expect(seen?.text == "new settings\n" && seen?.size == 13)
        #expect(copied.bytes == 13)
        let failed = try await local.upload { _, _ throws(SSHExecFailure) in ProcessResult(status: 1) }
        #expect(failed.bytes == 0)

        _ = try fixture.temp.folder("task/etc")
        var ran = false
        for path in ["etc", "missing.conf"] {
            let refused = SSHLocalCopy(transfer: try fixture.transfer("upload", path))
            await #expect(throws: SSHExecFailure.self) {
                _ = try await refused.upload { _, _ throws(SSHExecFailure) in
                    ran = true
                    return ProcessResult(status: 0)
                }
            }
        }
        #expect(!ran)
    }

    @Test("A link swapped in after the path was checked fails the copy and leads nowhere")
    func refusesSwappedLinks() async throws {
        let fixture = try Fixture()
        let outside = try fixture.temp.folder("outside")
        _ = try fixture.temp.folder("task/d")
        try fixture.temp.write("secret\n", to: "outside/key")
        try fixture.temp.write("mine\n", to: "task/f.txt")
        let download = SSHLocalCopy(transfer: try fixture.transfer("download", "d/agent.plist"))
        let upload = SSHLocalCopy(transfer: try fixture.transfer("upload", "f.txt"))

        // The agent swaps its folder and its file for links out while the call signs in.
        try FileManager.default.removeItem(at: fixture.task.appending(path: "d"))
        try FileManager.default.createSymbolicLink(at: fixture.task.appending(path: "d"), withDestinationURL: outside)
        try FileManager.default.removeItem(at: fixture.task.appending(path: "f.txt"))
        try FileManager.default.createSymbolicLink(
            at: fixture.task.appending(path: "f.txt"),
            withDestinationURL: outside.appending(path: "key")
        )

        var ran = false
        await #expect(throws: SSHExecFailure.self) {
            _ = try await download.download(part: "p1") { _ throws(SSHExecFailure) in
                ran = true
                return ProcessResult(status: 0)
            }
        }
        await #expect(throws: SSHExecFailure.self) {
            _ = try await upload.upload { _, _ throws(SSHExecFailure) in
                ran = true
                return ProcessResult(status: 0)
            }
        }
        #expect(!ran)
        let outsideNames = try FileManager.default.contentsOfDirectory(atPath: outside.path(percentEncoded: false))
        #expect(outsideNames == ["key"])
    }

    @Test("A folder whose real path is outside the copy's folders fails the copy before ssh runs")
    func refusesFoldersOutside() async throws {
        let fixture = try Fixture()
        let outside = try fixture.temp.folder("outside")
        // Checked when the folder was still inside, then the copy is pointed at a path the roots do not hold.
        var transfer = try fixture.transfer("download", "x.txt")
        transfer.localPath = outside.appending(path: "x.txt").path(percentEncoded: false)
        var ran = false
        await #expect(throws: SSHExecFailure.self) {
            _ = try await SSHLocalCopy(transfer: transfer).download(part: "p1") { _ throws(SSHExecFailure) in
                ran = true
                return ProcessResult(status: 0)
            }
        }
        #expect(!ran)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path(percentEncoded: false)).isEmpty)
    }
}
