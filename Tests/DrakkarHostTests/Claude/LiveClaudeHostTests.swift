import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarHost

/// `claude.*` against a real server's host and Claude Code's real release server, by hand only.
///
/// `DRAKKAR_LIVE_CLAUDE_HOST` is the command that runs the host's `proxy --stdio` there, words split by spaces
/// (`docker exec -i -u dev <container> /home/dev/.drakkar-host/bin/<build>/drakkar-host proxy --stdio`).
/// `DRAKKAR_LIVE_CLAUDE_INSTALL=1` installs the newest Claude Code there too (≈ 340 MB). The Mac's own `~/.claude`
/// is only read: its settings and instructions go to the server, as a sync would send them.
@Suite(
    "Claude Code on a live server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CLAUDE_HOST"] != nil)
)
struct LiveClaudeHostTests {
    private let environment = ProcessInfo.processInfo.environment

    private func connected() async throws -> HostClient {
        let command = try #require(environment["DRAKKAR_LIVE_CLAUDE_HOST"]).split(separator: " ").map(String.init)
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-claude", name: "Live Claude"),
                requiresExactBuild: false
            )
        )
        _ = try await client.connect(over: try ProcessTransport(command))
        return client
    }

    /// The Mac's instructions as a sync sends them.
    private func macInstructions() throws -> [AgentInstructionFile] {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")
        var files: [AgentInstructionFile] = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        let prefix = root.path(percentEncoded: false)
        while let url = walker?.nextObject() as? URL {
            let path = String(url.path(percentEncoded: false).dropFirst(prefix.count + (prefix.hasSuffix("/") ? 0 : 1)))
            if let first = path.split(separator: "/").first, !ClaudeInstructions.roots.contains(String(first)) {
                walker?.skipDescendants()
                continue
            }
            guard ClaudeInstructions.holds(path),
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            let data = try Data(contentsOf: url)
            files.append(
                AgentInstructionFile(
                    path: path,
                    sha256: SHA256Digest.hex(of: data),
                    executable: FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)),
                    content: data
                )
            )
        }
        return files
    }

    @Test("The Mac's settings and instructions go over, the sign-in starts, and an install runs when asked")
    func setUpClaude() async throws {
        let client = try await connected()
        let setup = HostAgentSetupClient(client: client, kind: .claude)
        let settingsFile = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/settings.json")
        let mac = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: settingsFile))
        let skipped = try await setup.syncSettings(mac).skipped
        print("live: settings.json keys left on the Mac: \(skipped.map { "\($0.key) (\($0.reason.rawValue))" })")

        let files = try macInstructions()
        let first = try await setup.syncInstructions(files)
        print("live: instructions \(files.count) files, written \(first.written), missing \(first.missing.count)")
        #expect(first.missing.isEmpty && first.refused.isEmpty)
        let again = try await setup.syncInstructions(
            files.map {
                var file = $0; file.content = nil; return file
            }
        )
        #expect(again.written == 0 && again.missing.isEmpty && again.removed == 0)
        #expect(try await setup.instructions().files.count == files.count)

        if environment["DRAKKAR_LIVE_CLAUDE_INSTALL"] == "1", await !install(with: setup) { return }
        let status = try await setup.status()
        print("live: installed \(status.installed)")
        guard !status.installed.isEmpty else { return }
        let auth = try await setup.authStatus()
        print("live: auth \(auth.method) signedIn \(auth.signedIn) expires \(String(describing: auth.expiresAt))")
        if auth.method == .none { try await startSignIn(with: setup) }
        await client.disconnect()
    }

    /// Installs the newest Claude Code; false, with an issue, when it did not install.
    private func install(with setup: HostAgentSetupClient) async -> Bool {
        var last: AgentInstallLine?
        var progress = 0
        for await line in setup.install(nil) {
            if case .downloading = line { progress += 1 }
            last = line
        }
        print("live: install ended with \(String(describing: last)) after \(progress) progress lines")
        guard case .installed = last else {
            Issue.record("Not installed: \(String(describing: last))")
            return false
        }
        return true
    }

    /// Starts a sign-in by account until it waits for the code, then gives it a wrong one.
    private func startSignIn(with setup: HostAgentSetupClient) async throws {
        let id = UUID()
        let login = (id: id, lines: setup.login(id))
        var told: [String] = []
        for await line in login.lines {
            switch line {
            case .signInPage(let page): told.append("page \(page.prefix(40))…")
            case .waitingForCode: told.append("code")
            case .enterCode: Issue.record("Claude shows no code to enter")
            case .signedIn, .failed: told.append("\(line)")
            }
            if told.count == 2 { break }
        }
        print("live: sign-in told \(told)")
        #expect(told.count == 2 && told.last == "code")
        try await setup.submit("not-a-code", to: login.id)
    }
}
