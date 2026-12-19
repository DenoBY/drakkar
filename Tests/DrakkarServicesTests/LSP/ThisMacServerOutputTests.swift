import DrakkarModel
import DrakkarTestSupport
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
        let mebibytes = 64
        let bytes = mebibytes * 1024 * 1024
        let done = folder.appending(path: "written")
        let progress = folder.appending(path: "progress")
        let channel = try await servers.start(
            LanguageServerLaunch(
                executable: "/bin/sh",
                arguments: ["-c", ServerOutput.script(mebibytes: mebibytes, progress: progress.path, done: done.path)],
                directory: folder.path,
                project: folder.path,
                environment: [:]
            )
        )
        // Nobody reads: the runner's limit and the connection's window hold the server back long before its last byte.
        let held = await ServerOutput.heldBack {
            (try? String(contentsOf: progress, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .newlines)) }
        }
        #expect(held.map { $0 < mebibytes } == true)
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

/// A server that writes MiB after MiB of output, and how far it got.
enum ServerOutput {
    /// The script: `progress` holds the MiB written so far, `done` is made after the last.
    static func script(mebibytes: Int, progress: String, done: String) -> String {
        "i=0; while [ $i -lt \(mebibytes) ]; do head -c 1048576 /dev/zero; i=$((i+1)); echo $i > '\(progress)'; done; "
            + ": > '\(done)'; exec cat"
    }

    /// The MiB the server got to once it started and then wrote no more for a few looks in a row: held back by its
    /// reader. `nil` when it never started or never stood still.
    static func heldBack(_ read: () async -> Int?) async -> Int? {
        var last: Int?
        var still = 0
        for _ in 0..<600 {
            let now = await read()
            if let now, now == last {
                still += 1
                if still == 5 { return now }
            } else {
                still = 0
            }
            last = now
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}
