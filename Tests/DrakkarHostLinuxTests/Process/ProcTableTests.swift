import DrakkarHost
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHostLinux

/// What `/proc` tells of the user's processes: which keep a worktree busy, and which an agent left running.
struct ProcTableTests {
    @Test func aChildOfTheUserIsSeenWithItsFolderArgumentsAndEnvironment() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-proc-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = folder
        child.environment = ["DRAKKAR_WORKSPACE_ID": "ws-1", "PATH": "/usr/bin:/bin"]
        try child.run()
        defer { child.terminate() }
        let pid = child.processIdentifier
        let table = ProcTable()
        // `run()` returns once the child's new program replaced the test's, as `vfork` lets its parent go on, before
        // the kernel lays out the program's arguments and environment: until then `cmdline` and `environ` read empty.
        let deadline = ContinuousClock.now + .seconds(5)
        while table.arguments(of: pid) == nil, ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }

        let process = try #require(table.snapshot().processes.first { $0.pid == pid })
        // No trailing slash: a working folder reads as `/proc/<pid>/cwd` gives it.
        #expect(process.directory + "/" == folder.resolvingSymlinksInPath().path(percentEncoded: false))
        #expect(process.name == "sleep")
        #expect(table.snapshot().parents[pid] == getpid())
        #expect(table.allPIDs().contains(pid))
        #expect(table.arguments(of: pid) == ["/bin/sleep", "30"])
        #expect(table.environmentValue("DRAKKAR_WORKSPACE_ID", of: pid) == .value("ws-1"))
        #expect(table.environmentValue("DRAKKAR_NOTHING", of: pid) == .unset)
        #expect(table.owner(of: pid) == getuid())
        #expect(table.members(ofGroup: getpgrp()).contains(getpid()))
    }

    @Test func aProcessOfAnotherUserTellsOnlyItsParentAndOwner() throws {
        let table = ProcTable(user: getuid() &+ 1)
        #expect(table.snapshot().processes.allSatisfy { $0.pid != getpid() })
        #expect(table.snapshot().parents[getpid()] == getppid())
        #expect(table.arguments(of: getpid()) == nil)
        #expect(table.environmentValue("PATH", of: getpid()) == .unreadable)
        #expect(table.owner(of: getpid()) == getuid())
    }

    @Test func noProcessOfThePidTellsNothing() {
        let table = ProcTable()
        #expect(table.arguments(of: Int32.max) == nil)
        #expect(table.environmentValue("PATH", of: Int32.max) == .unreadable)
        #expect(table.owner(of: Int32.max) == nil)
        #expect(table.members(ofGroup: 0).isEmpty)
        #expect(!table.isSessionShell(0))
        #expect(!table.isSessionShell(Int32.max))
    }

    @Test func aSessionLeaderIsTheShellAndAProgramItsChildStartedIsNot() throws {
        let table = ProcTable()
        let leader = getsid(0)
        try #require(leader > 0)
        #expect(table.isSessionShell(leader))
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        // A child of the session's leader counts as the shell, as a shell under `login` does.
        #expect(table.isSessionShell(child.processIdentifier) == (getpid() == leader))
    }

    @Test func statIsReadAfterTheLastParenthesisOfTheName() {
        let stat = "123 (a) b (c d)) S 77 88 99 0 -1\n"
        #expect(
            ProcTable.statFields(Array(stat.utf8))
                == ProcTable.Stat(name: "a) b (c d)", parent: 77, group: 88, session: 99)
        )
        #expect(ProcTable.statFields(Array("123 (x) S 77 88".utf8)) == nil)
        #expect(ProcTable.statFields(nil) == nil)
    }

    @Test func fieldsEndAtEachZeroByte() {
        #expect(ProcTable.fields(Array("a\0b c\0\0d\0".utf8)) == ["a", "b c", "", "d"])
        #expect(ProcTable.fields([]) == [])
    }

    @Test func theShellIsTheUsersOfThePasswordDatabase() throws {
        let entry = try #require(getpwuid(getuid()))
        let shell = String(cString: try #require(entry.pointee.pw_shell))
        let expected = shell.hasPrefix("/") ? shell : "/bin/sh"
        #expect(LinuxPlatform(logFile: nil, process: "test").shell == expected)
    }

    @Test func aNewFolderTellsWhenItWasMade() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-birth-\(UUID().uuidString)", directoryHint: .isDirectory)
        let before = Date()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = LinuxPlatform(logFile: nil, process: "test").creationDate(ofPath: folder.path(percentEncoded: false))
        // A file system that keeps no birth time, such as an old overlay, tells none; one that does, this one's.
        if let made { #expect(abs(made.timeIntervalSince(before)) < 5) }
    }
}
