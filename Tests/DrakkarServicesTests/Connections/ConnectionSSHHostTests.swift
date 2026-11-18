import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// `ssh-keyscan` and `ssh-keygen` that answer what the test says.
private final class HostProcesses: ProcessRunner {
    private let lines: Mutex<[String]>
    /// What a scan of only some key types (`-t`) shows; `nil` shows `lines`.
    private let typedLines = Mutex<[String]?>(nil)
    private let errors: String
    let scans = Mutex<[[String]]>([])

    init(lines: [String], errors: String = "") {
        self.lines = Mutex(lines)
        self.errors = errors
    }

    func show(_ shown: [String], whenTyped typed: [String]? = nil) {
        lines.withLock { $0 = shown }
        typedLines.withLock { $0 = typed }
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        if request.executable.hasSuffix("ssh-keyscan") {
            scans.withLock { $0.append(request.arguments) }
            let typed = request.arguments.contains("-t") ? typedLines.withLock { $0 } : nil
            let text = typed?.joined(separator: "\n") ?? lines.withLock { $0.joined(separator: "\n") }
            return ProcessResult(status: text.isEmpty ? 1 : 0, stdout: Data(text.utf8), stderr: Data(errors.utf8))
        }
        let line = String(bytes: request.input ?? Data(), encoding: .utf8) ?? ""
        let key = line.split(separator: " ").last.map(String.init) ?? ""
        return ProcessResult(status: 0, stdout: Data("256 SHA256:\(key.trimmingCharacters(in: .newlines)) host".utf8))
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

struct ConnectionSSHHostTests {
    private static let server = SSHServer(host: "example.com", user: "deploy", key: .stored)
    private static let rsa = "example.com ssh-rsa rsakey"
    private static let first = "example.com ssh-ed25519 firstkey"
    private static let second = "example.com ssh-ed25519 secondkey"

    private func hosts(_ processes: HostProcesses) throws -> (SSHKnownHosts, TempFolder) {
        let temp = try TempFolder()
        return (SSHKnownHosts(folder: AppSupportFolder(url: temp.url), processes: processes), temp)
    }

    @Test("A host's strongest key is offered, then trusted, and a changed key says what was trusted")
    func hostStates() async throws {
        let processes = HostProcesses(lines: [Self.rsa, Self.first])
        let (known, temp) = try hosts(processes)
        defer { withExtendedLifetime(temp) {} }

        guard case .unconfirmed(let key) = await known.state(of: Self.server) else {
            Issue.record("the first key is not asked about")
            return
        }
        #expect(key.line == Self.first)
        #expect(key.typeName == "ED25519")

        try known.replaceKeys(of: Self.server, with: key)
        #expect(await known.state(of: Self.server) == .confirmed)

        processes.show([Self.second])
        guard case .changed(let new, let was) = await known.state(of: Self.server) else {
            Issue.record("the changed key is not noticed")
            return
        }
        #expect(was == "SHA256:firstkey")

        try known.replaceKeys(of: Self.server, with: new)
        #expect(await known.state(of: Self.server) == .confirmed)
        let file = try String(contentsOf: known.file, encoding: .utf8)
        #expect(!file.contains("firstkey"))
    }

    @Test("A slow host that shows only other key types is asked for the trusted type, and is no changed key")
    func partialScan() async throws {
        let processes = HostProcesses(lines: [Self.first])
        let (known, temp) = try hosts(processes)
        defer { withExtendedLifetime(temp) {} }
        guard case .unconfirmed(let key) = await known.state(of: Self.server) else {
            Issue.record("the first key is not asked about")
            return
        }
        try known.replaceKeys(of: Self.server, with: key)

        processes.show([Self.rsa], whenTyped: [Self.first])
        #expect(await known.state(of: Self.server) == .confirmed)
        #expect(processes.scans.withLock { $0.last?.contains("ed25519") } == true)

        processes.show([Self.rsa], whenTyped: [])
        #expect(await known.state(of: Self.server) == .confirmed)

        processes.show([Self.rsa], whenTyped: [Self.second])
        guard case .changed(let new, _) = await known.state(of: Self.server) else {
            Issue.record("a changed key of the trusted type is not noticed")
            return
        }
        #expect(new.line == Self.second)
    }

    @Test("A host that refuses is unreachable; one that stays silent past the limit timed out")
    func unreachable() async throws {
        let refusing = HostProcesses(lines: [], errors: "write (example.com): Broken pipe\n")
        let (known, temp) = try hosts(refusing)
        defer { withExtendedLifetime(temp) {} }
        #expect(await known.state(of: Self.server) == .unreachable)
        // ssh-keyscan's own 5 s would cut a slow server off.
        #expect(refusing.scans.withLock { $0.first.map { Array($0.prefix(2)) } } == ["-T", "15"])

        let (silent, other) = try hosts(HostProcesses(lines: []))
        defer { withExtendedLifetime(other) {} }
        #expect(await silent.state(of: Self.server) == .timedOut)
    }

    @Test("A key file says whether it asks for a passphrase, other files are no keys")
    func keyHeads() {
        func openSSH(_ cipher: String) -> String {
            let body = Data("openssh-key-v1\0\0\0\0\u{4}\(cipher)".utf8).base64EncodedString()
            return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n"
        }
        #expect(SSHKeyFiles.isEncrypted(head: openSSH("none")) == false)
        #expect(SSHKeyFiles.isEncrypted(head: openSSH("aes256-ctr")) == true)
        #expect(SSHKeyFiles.isEncrypted(head: "-----BEGIN RSA PRIVATE KEY-----\nabc") == false)
        #expect(SSHKeyFiles.isEncrypted(head: "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED") == true)
        #expect(SSHKeyFiles.isEncrypted(head: "-----BEGIN ENCRYPTED PRIVATE KEY-----\nabc") == true)
        #expect(SSHKeyFiles.isEncrypted(head: "ssh-ed25519 AAAA key@host") == nil)
    }

    @Test("A deleted connection's Undo puts each file back as it was")
    func restore() async throws {
        let temp = try TempFolder()
        let config = ConnectionsConfig(folder: AppSupportFolder(url: temp.url), keychain: FakeKeychain(items: [:]))
        let allowed = Connection(name: "a", kind: .mcpHTTP(MCPHTTPServer(url: "http://x/mcp")))
        let waiting = Connection(name: "a", kind: .mcpHTTP(MCPHTTPServer(url: "http://y/mcp")))
        _ = try await config.saveFromForm(allowed, replacing: nil)
        try await config.propose(waiting)
        let entry = try #require(await config.snapshot().entry(named: "a"))
        try await config.remove("a")

        try await config.restore(entry)

        let back = try #require(await config.snapshot().entry(named: "a"))
        #expect(back.allowed == allowed)
        #expect(back.current == waiting)
        await #expect(throws: ConnectionsConfigError.self) { try await config.restore(entry) }
    }
}
