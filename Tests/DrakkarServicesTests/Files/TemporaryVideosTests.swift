import Darwin
import DrakkarCore
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

struct TemporaryVideosTests {
    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    @Test("A copy holds the video's bytes under the process's folder and goes with its folder once released")
    func copyGoesWhenReleased() async throws {
        let root = try TempFolder()
        let videos = TemporaryVideos(root: root.url)
        var copy: (any VideoCopy)? = try await videos.copy(Data("frames".utf8), name: "talk.mov")
        let url = try #require(copy?.url)
        let folder = url.deletingLastPathComponent()
        #expect(url.lastPathComponent == "talk.mov")
        #expect(folder.deletingLastPathComponent().lastPathComponent == "\(getpid())")
        #expect(try Data(contentsOf: url) == Data("frames".utf8))
        copy = nil
        #expect(!exists(folder))
        withExtendedLifetime(root) {}
    }

    @Test("Leftovers of processes gone, and of this one's number, go; a running process keeps its copies")
    func leftovers() async throws {
        let root = try TempFolder()
        let running = try root.folder("\(getppid())/copy")
        let notRunning = try root.folder("99999999/copy")
        let mine = try root.folder("\(getpid())/copy")
        let stray = try root.folder("stray")
        await TemporaryVideos(root: root.url).removeLeftovers()
        #expect(exists(running))
        #expect(!exists(notRunning))
        #expect(!exists(mine))
        #expect(!exists(stray))
        withExtendedLifetime(root) {}
    }
}
