import DrakkarHost
import DrakkarHostDarwin
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarServices

@Suite("Live registry processes", .hangGuard)
struct LiveRegistryTests {
    /// This Mac's host platform, which tells when a process started.
    private static let platform = DarwinPlatform(processes: SystemProcessRunner())

    private static func start(of pid: Int32) -> ProcessStart {
        platform.processStart(of: pid)
    }

    /// When the process `pid` started, as this Mac's host reads it.
    private static func processStart(of pid: Int32) -> Date? {
        if case .at(let date) = start(of: pid) { date } else { nil }
    }

    /// `date` as Claude Code writes `procStart`: `ps -o lstart=` in UTC.
    private func lstart(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.string(from: date)
    }

    @Test("A registry file counts while its own process runs, not a later one with its pid")
    func sameProcess() throws {
        let started = try #require(Self.processStart(of: getpid()))
        let own = LiveSession(pid: getpid(), sessionID: "s", processStart: started)
        #expect(ClaudeSessions.isRunning(own, processStart: Self.start(of:)))
        let reused = LiveSession(pid: getpid(), sessionID: "s", processStart: started.addingTimeInterval(-60))
        #expect(!ClaudeSessions.isRunning(reused, processStart: Self.start(of:)))
        #expect(ClaudeSessions.isRunning(LiveSession(pid: getpid(), sessionID: "s"), processStart: Self.start(of:)))
    }

    @Test("Without procStart, a process that started after the session is a later one with its pid")
    func startedAfterSession() throws {
        let started = try #require(Self.processStart(of: getpid()))
        let own = LiveSession(pid: getpid(), sessionID: "s", startedAt: started.addingTimeInterval(3))
        #expect(ClaudeSessions.isRunning(own, processStart: Self.start(of:)))
        let reused = LiveSession(pid: getpid(), sessionID: "s", startedAt: started.addingTimeInterval(-60))
        #expect(!ClaudeSessions.isRunning(reused, processStart: Self.start(of:)))
    }

    @Test("A pid of another user's process is not a claude of ours")
    func otherUser() {
        #expect(!ClaudeSessions.isRunning(LiveSession(pid: 1, sessionID: "s"), processStart: Self.start(of:)))
        #expect(!ClaudeSessions.isRunning(LiveSession(pid: 0, sessionID: "s"), processStart: Self.start(of:)))
    }

    @Test("procStart is read as the time in UTC, padded days too")
    func procStart() throws {
        let date = Date(timeIntervalSince1970: 1_791_331_200)
        let text = lstart(date).replacingOccurrences(of: " 7 ", with: "  7 ")
        let json = #"{"pid":7,"sessionId":"s","procStart":"\#(text)"}"#
        #expect(try LiveSession(json: Data(json.utf8)).processStart == date)
        let broken = #"{"pid":7,"sessionId":"s","procStart":"yesterday"}"#
        #expect(try LiveSession(json: Data(broken.utf8)).processStart == nil)
    }

    @Test("A procStart far from the session's start is not trusted; a close one is")
    func procStartAgainstStartedAt() throws {
        let date = Date(timeIntervalSince1970: 1_791_331_200)
        func session(startedAfter seconds: Double) throws -> LiveSession {
            let startedAt = Int((date.timeIntervalSince1970 + seconds) * 1000)
            let json = #"{"pid":7,"sessionId":"s","procStart":"\#(lstart(date))","startedAt":\#(startedAt)}"#
            return try LiveSession(json: Data(json.utf8))
        }
        #expect(try session(startedAfter: 2).processStart == date)
        #expect(try session(startedAfter: 3 * 3600).processStart == nil)
    }

    @Test("Without a registry, Claude Code's folder is watched until the registry appears, then the registry alone")
    func registryAppears() async throws {
        let temp = try TempFolder()
        let home = ClaudeFolders(root: try temp.folder("claude"))
        let watcher = FakeFileWatcher()
        let store = ClaudeSessions(home: ClaudeFolders(root: home.root), watcher: watcher, follower: watcher) { _ in
            true
        }
        var updates = store.liveSessionUpdates().makeAsyncIterator()
        #expect(await updates.next()?.isEmpty == true)
        #expect(await eventually { watcher.watchedRoots.withLock { $0 } == [home.root] })
        try temp.write(#"{"pid":7,"sessionId":"s"}"#, to: "claude/sessions/7.json")
        watcher.send([FileEvent(path: home.sessions.path(percentEncoded: false), flags: .created)])
        #expect(await updates.next()?.map(\.sessionID) == ["s"])
        #expect(await eventually { watcher.watchedRoots.withLock { $0 } == [home.root, home.sessions] })
    }
}
