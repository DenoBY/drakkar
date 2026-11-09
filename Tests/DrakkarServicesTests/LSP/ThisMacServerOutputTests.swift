import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

/// This Mac's host holds back a language server whose output nobody reads, as a server's host does.
///
/// The app's runner stops reading its pipes past the limit of ``ProcessOutput``, and the program waits on them.
@Suite("This Mac's server output")
struct ThisMacServerOutputTests {
    @Test("A server waits for its output to be read")
    func aServerWaitsForItsOutputToBeRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-output-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = ThisMacLanguageServers(home: folder.path, cacheFolder: folder.path)
        let (servers, _) = try await host.connect()
        let bytes = 64 * 1024 * 1024
        let done = folder.appending(path: "written")
        let channel = try await servers.start(
            LanguageServerLaunch(
                executable: "/bin/sh",
                arguments: ["-c", "head -c \(bytes) /dev/zero; : > '\(done.path)'; exec cat"],
                directory: folder.path,
                environment: [:]
            )
        )
        // Nobody reads: the runner's limit and the connection's window hold the server back long before its last byte.
        try await Task.sleep(for: .seconds(1))
        #expect(!FileManager.default.fileExists(atPath: done.path))

        var read = 0
        for await data in channel.output {
            read += data.count
            if read >= bytes { break }
        }
        #expect(read == bytes)
        #expect(await eventually { FileManager.default.fileExists(atPath: done.path) })
        await channel.stop()
    }
}
