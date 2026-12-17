import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("The stamp of a copy's git files")
struct AgentFilesSignalTests {
    @Test("A ref rewritten at its size, inode and time is a move all the same")
    func refRewrittenInPlace() throws {
        let temp = try TempFolder()
        let common = temp.url.appending(path: "repo.git", directoryHint: .isDirectory)
        let gitdir = common.appending(path: "worktrees/ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: gitdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: common.appending(path: "refs/heads", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        try Data("../..\n".utf8).write(to: gitdir.appending(path: "commondir"))
        try Data("ref: refs/heads/ws\n".utf8).write(to: gitdir.appending(path: "HEAD"))
        try Data((String(repeating: "a", count: 40) + "\n").utf8).write(to: common.appending(path: "refs/heads/ws"))
        let main = common.appending(path: "refs/heads/main")
        try Data((String(repeating: "b", count: 40) + "\n").utf8).write(to: main)
        let path = main.path(percentEncoded: false)
        var before = stat()
        try #require(stat(path, &before) == 0)
        let signal = try #require(AgentFilesSync.signal(gitdir: gitdir, baseRef: "main"))

        let handle = try FileHandle(forWritingTo: main)
        try handle.write(contentsOf: Data((String(repeating: "c", count: 40) + "\n").utf8))
        try handle.close()
        #if canImport(Darwin)
            var times = [before.st_atimespec, before.st_mtimespec]
        #else
            var times = [before.st_atim, before.st_mtim]
        #endif
        try #require(utimensat(AT_FDCWD, path, &times, 0) == 0)
        var after = stat()
        try #require(stat(path, &after) == 0)
        try #require(after.st_ino == before.st_ino && after.st_size == before.st_size)

        #expect(AgentFilesSync.signal(gitdir: gitdir, baseRef: "main") != signal)
    }
}
