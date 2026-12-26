import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The `sessions.*` group: Claude Code's sessions on the host's machine, read and followed through its client.
extension HostSuites.HostConformanceTests {
    /// The sessions of `host` behind a connected client of its build.
    func sessions(of host: any HostUnderTest) async throws -> HostSessionStore {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        return HostSessionStore(client: client)
    }

    /// A project folder of the test's own, which the host's Claude Code would have run in.
    static func projectFolder() -> String {
        "/projects/sundial-\(UUID().uuidString)"
    }

    /// The transcript of `session` run in `folder`, in Claude Code's folder `claude`.
    static func transcript(_ session: String, of folder: String, in claude: URL) -> URL {
        let name = ProjectFolderName.encode(folder)
        return claude.appending(path: "projects/\(name)/\(session).jsonl")
    }

    static func userLine(_ text: String, cwd: String) -> String {
        #"{"type":"user","uuid":"u1","timestamp":"2026-10-12T14:00:00.000Z","cwd":"\#(cwd)","#
            + #""entrypoint":"cli","gitBranch":"main","message":{"role":"user","content":"\#(text)"}}"# + "\n"
    }

    static func answerLine(_ text: String, cwd: String) -> String {
        #"{"type":"assistant","uuid":"a1","parentUuid":"u1","timestamp":"2026-10-12T14:00:05.000Z","#
            + #""cwd":"\#(cwd)","#
            + #""message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"# + "\n"
    }

    /// Writes `text` to `file` now and again until cancelled: FSEvents starts telling a moment after its stream is
    /// made, later on a loaded machine, and a change before that is not told.
    static func writing(_ text: String, to file: URL, on host: any HostUnderTest) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await host.disk.write(text, to: file)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    @Test(arguments: HostKind.allCases)
    func sessionsAndTranscriptsAreWhatTheMachinesDiskHolds(kind: HostKind) async throws {
        try await kind.withFreshHost { host, claude in
            let store = try await sessions(of: host)
            let folder = Self.projectFolder()
            let file = Self.transcript("11111111-1111-1111-1111-111111111111", of: folder, in: claude)
            try await host.disk.write(
                Self.userLine("Hello", cwd: folder) + Self.answerLine("Hi", cwd: folder),
                to: file
            )
            let listed = await store.sessions(
                in: SessionScope(directories: [URL(filePath: folder, directoryHint: .isDirectory)])
            )
            #expect(listed.map(\.id) == ["11111111-1111-1111-1111-111111111111"])
            #expect(try await store.transcript(at: file, of: .claude).last == .answer(markdown: "Hi"))
            #expect(await store.hasTranscript(ofSession: "11111111-1111-1111-1111-111111111111") == true)
        }
    }

    @Test(arguments: HostKind.allCases)
    func followedTranscriptComesWholeThenWithEachAppend(kind: HostKind) async throws {
        try await kind.withFreshHost { host, claude in
            let store = try await sessions(of: host)
            let folder = Self.projectFolder()
            let file = Self.transcript("s", of: folder, in: claude)
            try await host.disk.write(Self.userLine("Hello", cwd: folder), to: file)
            var updates = store.followTranscript(at: file, of: .claude).makeAsyncIterator()
            #expect(try await updates.next()?.count == 1)
            try await host.disk.append(Self.answerLine("Hi", cwd: folder), to: file)
            let grown = try await updates.next()
            #expect(grown?.count == 2)
            #expect(grown?.last == .answer(markdown: "Hi"))
        }
    }

    @Test(arguments: HostKind.allCases)
    func updatesOfAScopeComeAfterItsTranscriptIsWritten(kind: HostKind) async throws {
        try await kind.withFreshHost { host, claude in
            let store = try await sessions(of: host)
            let folder = Self.projectFolder()
            var updates = store.sessionUpdates(
                in: SessionScope(directories: [URL(filePath: folder, directoryHint: .isDirectory)])
            ).makeAsyncIterator()
            #expect(await updates.next()?.isEmpty == true)
            // The folders of the transcript do not exist yet: the host follows them as they come.
            let writer = Self.writing(
                Self.userLine("Hello", cwd: folder),
                to: Self.transcript("s", of: folder, in: claude),
                on: host
            )
            var listed: [SessionSummary]?
            while let next = await updates.next() {
                listed = next
                if !next.isEmpty { break }
            }
            writer.cancel()
            await writer.value
            #expect(listed?.map(\.id) == ["s"])
        }
    }

    @Test(arguments: HostKind.allCases)
    func runningSessionIsTheProcessThatWroteItNotALaterOneWithItsPid(kind: HostKind) async throws {
        try await kind.withFreshHost { host, claude in
            let store = try await sessions(of: host)
            // A process of the host's user that runs through the test: this one, or the home's daemon.
            let pid: Int32
            if let fresh = host as? FreshLinuxHost {
                pid = try #require(try await fresh.home.processes(of: nil, running: "daemon").first)
            } else {
                pid = getpid()
            }
            var live = store.liveSessionUpdates().makeAsyncIterator()
            #expect(await live.next() == [])
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let registry = claude.appending(path: "sessions/\(pid).json")
            let written = #"{"pid":\#(pid),"sessionId":"s","status":"busy","startedAt":\#(now)}"#
            let writer = Self.writing(written, to: registry, on: host)
            var running: [AgentPresence]?
            while let next = await live.next() {
                running = next
                if !next.isEmpty { break }
            }
            writer.cancel()
            await writer.value
            #expect(running?.map(\.sessionID) == ["s"])
            #expect(running?.first?.status == .busy)
            #if os(Linux)
                // The engine in this process has the tests' platform, which does not tell when a process started.
                guard host is FreshLinuxHost else { return }
            #endif
            // A session that started two days ago: the process with its pid now is a later one.
            let earlier = now - 2 * 24 * 3600 * 1000
            try await host.disk.write(
                #"{"pid":\#(pid),"sessionId":"s","status":"busy","startedAt":\#(earlier)}"#,
                to: registry
            )
            #expect(await eventually { await store.liveSessions().isEmpty })
        }
    }
}
