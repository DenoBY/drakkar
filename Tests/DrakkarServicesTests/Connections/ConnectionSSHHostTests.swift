import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// `ssh-keyscan` and `ssh-keygen` that answer what the test says, for the one key type a scan asks for.
private final class HostProcesses: ProcessRunner {
    private let lines: Mutex<[String]>
    private let errors: String
    /// Whether the host answers as an SSH server, which names itself in a `#` line even with no key of the type.
    private let answers: Bool
    /// The arguments of each scan, in order.
    let scans = Mutex<[[String]]>([])

    init(lines: [String], errors: String = "", answers: Bool = true) {
        self.lines = Mutex(lines)
        self.errors = errors
        self.answers = answers
    }

    func show(_ shown: [String]) {
        lines.withLock { $0 = shown }
    }

    /// The types the scans asked for, in order.
    var scannedTypes: [String] {
        scans.withLock { $0.compactMap { arguments in arguments.firstIndex(of: "-t").map { arguments[$0 + 1] } } }
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        if request.executable.hasSuffix("ssh-keyscan") {
            scans.withLock { $0.append(request.arguments) }
            let type = request.arguments.firstIndex(of: "-t").map { request.arguments[$0 + 1] }
            let shown = lines.withLock { $0 }.filter { type == nil || Self.scanType(of: $0) == type }
            let banner = answers && errors.isEmpty ? ["# example.com:22 SSH-2.0-OpenSSH_10.3"] : []
            let text = (banner + shown).joined(separator: "\n")
            return ProcessResult(status: shown.isEmpty ? 1 : 0, stdout: Data(text.utf8), stderr: Data(errors.utf8))
        }
        let line = String(bytes: request.input ?? Data(), encoding: .utf8) ?? ""
        let key = line.split(separator: " ").last.map(String.init) ?? ""
        return ProcessResult(status: 0, stdout: Data("256 SHA256:\(key.trimmingCharacters(in: .newlines)) host".utf8))
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    private static func scanType(of line: String) -> String {
        let type = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        return type.hasPrefix("ecdsa") ? "ecdsa" : type.replacing("ssh-", with: "")
    }
}

struct ConnectionSSHHostTests {
    private static let server = SSHServer(host: "example.com", user: "deploy", key: .stored)
    private static let rsa = "example.com ssh-rsa rsakey"
    private static let ecdsa = "example.com ecdsa-sha2-nistp256 ecdsakey"
    private static let first = "example.com ssh-ed25519 firstkey"
    private static let second = "example.com ssh-ed25519 secondkey"

    private func hosts(_ processes: HostProcesses) throws -> (SSHKnownHosts, TempFolder) {
        let temp = try TempFolder()
        return (SSHKnownHosts(folder: AppSupportFolder(url: temp.url), processes: processes), temp)
    }

    @Test("A first contact asks for one key type at a time, ed25519, ecdsa, rsa, and offers the first key found")
    func firstContactByType() async throws {
        let processes = HostProcesses(lines: [Self.rsa, Self.first])
        let (known, temp) = try hosts(processes)
        defer { withExtendedLifetime(temp) {} }
        guard case .unconfirmed(let key) = await known.state(of: Self.server) else {
            Issue.record("the first key is not asked about")
            return
        }
        #expect(key.line == Self.first)
        #expect(key.typeName == "ED25519")
        // ssh-keyscan's own 5 s would cut a slow server off.
        #expect(processes.scans.withLock { $0 } == [["-T", "15", "-p", "22", "-t", "ed25519", "example.com"]])

        let older = HostProcesses(lines: [Self.rsa, Self.ecdsa])
        let (olderKnown, olderTemp) = try hosts(older)
        defer { withExtendedLifetime(olderTemp) {} }
        let offered = SSHHostKey(line: Self.ecdsa, fingerprint: "SHA256:ecdsakey")
        #expect(await olderKnown.state(of: Self.server) == .unconfirmed(key: offered))
        #expect(older.scannedTypes == ["ed25519", "ecdsa"])

        let oldest = HostProcesses(lines: [Self.rsa])
        let (oldestKnown, oldestTemp) = try hosts(oldest)
        defer { withExtendedLifetime(oldestTemp) {} }
        #expect(await oldestKnown.scan(Self.server).map(\.line) == [Self.rsa])
        #expect(oldest.scannedTypes == ["ed25519", "ecdsa", "rsa"])
    }

    @Test("A host with a trusted key is never scanned: ssh checks its key as it signs in")
    func knownHostNeverScans() async throws {
        let processes = HostProcesses(lines: [Self.first])
        let (known, temp) = try hosts(processes)
        defer { withExtendedLifetime(temp) {} }
        try known.confirm([SSHHostKey(line: Self.first, fingerprint: "SHA256:firstkey")])

        #expect(await known.state(of: Self.server) == .confirmed)
        processes.show([Self.second])
        #expect(await known.state(of: Self.server) == .confirmed)
        #expect(processes.scans.withLock { $0 }.isEmpty)
    }

    @Test("A host whose key line is part of another host's line still becomes confirmed")
    func keyLineInsideAnother() throws {
        let (known, temp) = try hosts(HostProcesses(lines: []))
        defer { withExtendedLifetime(temp) {} }
        try known.confirm([SSHHostKey(line: "www.example.com ssh-ed25519 firstkey", fingerprint: "SHA256:firstkey")])
        try known.confirm([SSHHostKey(line: Self.first, fingerprint: "SHA256:firstkey")])

        #expect(known.isConfirmed(Self.server))
    }

    @Test("A key ssh refused is asked for by the trusted type, and the new key replaces the one trusted")
    func changedKey() async throws {
        let processes = HostProcesses(lines: [Self.rsa, Self.second])
        let (known, temp) = try hosts(processes)
        defer { withExtendedLifetime(temp) {} }
        try known.confirm([SSHHostKey(line: Self.first, fingerprint: "SHA256:firstkey")])

        let question = try #require(await known.changedKey(of: Self.server))
        #expect(question.key.line == Self.second)
        #expect(question.was == "SHA256:firstkey")
        #expect(processes.scannedTypes == ["ed25519"])

        try known.replaceKeys(of: Self.server, with: question.key)
        let file = try String(contentsOf: known.file, encoding: .utf8)
        #expect(!file.contains("firstkey"))
        #expect(await known.state(of: Self.server) == .confirmed)
    }

    @Test("A host that shows its trusted key, or no key of the trusted type, has no changed key to ask about")
    func noChangedKey() async throws {
        let processes = HostProcesses(lines: [Self.rsa, Self.first])
        let (known, temp) = try hosts(processes)
        defer { withExtendedLifetime(temp) {} }
        try known.confirm([SSHHostKey(line: Self.first, fingerprint: "SHA256:firstkey")])
        #expect(await known.changedKey(of: Self.server) == nil)

        processes.show([Self.rsa])
        #expect(await known.changedKey(of: Self.server) == nil)
        #expect(processes.scannedTypes == ["ed25519", "ed25519"])
    }

    @Test("A host that refuses is unreachable and one silent past the limit timed out, each after one scan")
    func unreachable() async throws {
        let refusing = HostProcesses(lines: [], errors: "write (example.com): Broken pipe\n")
        let (known, temp) = try hosts(refusing)
        defer { withExtendedLifetime(temp) {} }
        #expect(await known.state(of: Self.server) == .unreachable)
        #expect(refusing.scannedTypes == ["ed25519"])

        let silentHost = HostProcesses(lines: [], answers: false)
        let (silent, other) = try hosts(silentHost)
        defer { withExtendedLifetime(other) {} }
        #expect(await silent.state(of: Self.server) == .timedOut)
        #expect(silentHost.scannedTypes == ["ed25519"])

        let keyless = HostProcesses(lines: [])
        let (none, third) = try hosts(keyless)
        defer { withExtendedLifetime(third) {} }
        #expect(await none.state(of: Self.server) == .unreachable)
        #expect(keyless.scannedTypes == ["ed25519", "ecdsa", "rsa"])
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
        try await config.editFile(waiting)
        let entry = try #require(await config.snapshot().entry(named: "a"))
        try await config.remove("a")

        try await config.restore(entry)

        let back = try #require(await config.snapshot().entry(named: "a"))
        #expect(back.allowed == allowed)
        #expect(back.current == waiting)
        await #expect(throws: ConnectionsConfigError.self) { try await config.restore(entry) }
    }
}
