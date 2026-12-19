import Darwin
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// `/env` gives a pane's secrets only to a process of that pane, whatever token and pane id the caller sends.
@Suite("Secrets of a pane's caller", .hangGuard)
struct EnvironmentCallerTests {
    @Test("Another session's process with the right token and pane id gets 403; one of the pane's session the secrets")
    func onlyThePanesProcessGetsTheSecrets() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-env-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k", peers: DarwinLoopbackPeers())
        let endpoint = try await server.start()
        let paneSession = Mutex<Int32?>(nil)
        let asked = Mutex(0)
        await server.provideAgentEnvironment(
            AgentEnvironmentProvider(
                paneSession: { $0 == "pane-a" ? paneSession.withLock { $0 } : nil },
                secrets: { _ in
                    asked.withLock { $0 += 1 }
                    return ["A_KEY": "a"]
                }
            )
        )
        let url = endpoint.url.deletingLastPathComponent().appending(path: "env").absoluteString

        let pane = try Caller(in: folder, name: "pane", url: url)
        paneSession.withLock { $0 = getsid(pane.pid) }
        let foreigner = try Caller(in: folder, name: "foreigner", url: url)
        #expect(getsid(foreigner.pid) != getsid(pane.pid))

        let refused = try await foreigner.ask()
        #expect(refused.status == "403" && refused.body.isEmpty)
        #expect(asked.withLock { $0 } == 0)
        let given = try await pane.ask()
        #expect(given.status == "200" && given.body == "export A_KEY=a\n")
        await server.stop()
    }

    /// A `curl` of the pane `pane-a` with the server's token, run by `/bin/sh` in a process session of its own, as a
    /// terminal's shell runs; it posts once ``ask()`` lets it.
    private struct Caller {
        let pid: pid_t
        private let go: URL
        private let status: URL
        private let body: URL

        init(in folder: URL, name: String, url: String) throws {
            go = folder.appending(path: "\(name).go")
            status = folder.appending(path: "\(name).status")
            body = folder.appending(path: "\(name).body")
            let script = """
                while [ ! -e "$1" ]; do sleep 0.02; done
                curl -s --noproxy '*' -m 10 -o "$3" -w '%{http_code}' -d '' \
                  -H 'X-Drakkar-Token: t0k' -H 'X-Drakkar-Agent: pane-a' "$4" > "$2.part" && mv "$2.part" "$2"
                """
            let arguments = ["/bin/sh", "-c", script, "sh", go.path, status.path, body.path, url]
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
            var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            var environment: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
            defer { environment.forEach { free($0) } }
            var pid: pid_t = 0
            try #require(posix_spawn(&pid, "/bin/sh", nil, &attributes, &argv, &environment) == 0)
            self.pid = pid
        }

        func ask() async throws -> (status: String, body: String) {
            try Data().write(to: go)
            var exit: Int32 = 0
            // Polled: a blocking wait would hold a thread of the pool the server answers on.
            while waitpid(pid, &exit, WNOHANG) == 0 { try await Task.sleep(for: .milliseconds(20)) }
            return (
                (try? String(contentsOf: status, encoding: .utf8)) ?? "",
                (try? String(contentsOf: body, encoding: .utf8)) ?? ""
            )
        }
    }
}
