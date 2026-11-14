import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarRemote

/// A private folder with a short path: a Unix socket path holds at most 103 bytes.
final class ShortDirectory: Sendable {
    let directory: PrivateDirectory

    init() throws {
        let suffix = UUID().uuidString.prefix(8)
        directory = try PrivateDirectory.prepare(FileManager.default.temporaryDirectory.path + "/dr-\(suffix)")
    }

    deinit {
        try? FileManager.default.removeItem(atPath: directory.path)
    }
}

/// Runs a program to its end without blocking a thread.
///
/// - Returns: Its exit status and stdout.
func runToEnd(_ executable: String, _ arguments: [String], environment: [String: String]) async throws
    -> (status: Int32, output: String)
{
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    process.environment = environment
    let output = Pipe()
    process.standardOutput = output
    process.standardInput = FileHandle.nullDevice
    let status = try await withCheckedThrowingContinuation { continuation in
        process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            continuation.resume(throwing: error)
        }
    }
    let data = try output.fileHandleForReading.readToEnd() ?? Data()
    return (status, String(bytes: data, encoding: .utf8) ?? "")
}

struct AskpassPromptTests {
    @Test func readsWhatSSHAsks() {
        let hostKey = """
            The authenticity of host '[127.0.0.1]:41000 ([127.0.0.1]:41000)' can't be established.
            ED25519 key fingerprint is SHA256:abc.
            Are you sure you want to continue connecting (yes/no/[fingerprint])?
            """
        #expect(AskpassPrompt(text: hostKey, hint: "").kind == .hostKey)
        #expect(AskpassPrompt(text: "deno@10.0.0.5's password: ", hint: "").kind == .password)
        #expect(AskpassPrompt(text: "(deno@box) Password: ", hint: "").kind == .verificationCode)
        #expect(
            AskpassPrompt(text: "Enter passphrase for key '/Users/me/.ssh/id_ed25519': ", hint: "").kind == .passphrase
        )
        #expect(AskpassPrompt(text: "Verification code: ", hint: "").kind == .verificationCode)
        #expect(AskpassPrompt(text: "Allow use of key x?", hint: "confirm").kind == .confirmation)
        #expect(AskpassPrompt(text: "Confirm user presence for key", hint: "none").kind == .notice)
        #expect(AskpassPrompt(text: "(deno@box) Verification code: ", hint: "").isSecret)
        #expect(AskpassPrompt(kind: .password, text: "").isSecret && !AskpassPrompt(kind: .hostKey, text: "").isSecret)
    }
}

struct AskpassSpoofingTests {
    /// A server writes keyboard-interactive questions; ssh puts `(user@host) ` before them.
    @Test(
        arguments: [
            "(deno@box) Enter passphrase for key '/Users/me/.ssh/id_ed25519': ",
            "(deno@box) The authenticity of host 'box' can't be established.\nAre you sure you want to continue connecting (yes/no)?",
            "(deno@box) deno@box's password: ",
            "Are you sure you want to continue connecting (yes/no/[fingerprint])?",
            "Your passphrase please: ",
        ]
    )
    func serverTextIsACodeWhateverItSays(text: String) {
        #expect(AskpassPrompt(text: text, hint: "").kind == .verificationCode)
    }
}

@Suite(.hangGuard)
struct AskpassServerTests {
    let folder: ShortDirectory
    let server: AskpassServer

    init() throws {
        folder = try ShortDirectory()
        server = try AskpassServer.start(in: folder.directory)
    }

    func ask(_ prompt: String, with session: AskpassSession, hint: String? = nil) async throws -> (
        status: Int32, output: String
    ) {
        var environment = ProcessInfo.processInfo.environment.merging(session.environment) { $1 }
        environment["SSH_ASKPASS_PROMPT"] = hint
        let helper = try #require(session.environment["SSH_ASKPASS"])
        return try await runToEnd(helper, [prompt], environment: environment)
    }

    @Test func answerGoesToSSHOnce() async throws {
        let asked = Mutex<[AskpassPrompt]>([])
        let session = server.register { prompt in
            asked.withLock { $0.append(prompt) }
            return .text("pa ss'word$")
        }
        let reply = try await ask("deno@box's password: ", with: session)
        #expect(reply.status == 0)
        #expect(reply.output == "pa ss'word$\n")
        #expect(asked.withLock { $0 } == [AskpassPrompt(kind: .password, text: "deno@box's password: ")])
        #expect(!session.promptCancelled)
        session.end()
    }

    /// Sends a request through `nc` as the helper does, its parts `pause` apart.
    func send(_ parts: [String], pause: String, with session: AskpassSession) async throws -> String {
        let script = parts.map { "printf '\($0)'" }.joined(separator: "; sleep \(pause); ")
        let environment = ProcessInfo.processInfo.environment.merging(session.environment) { $1 }
        let socket = try #require(session.environment["DRAKKAR_ASKPASS_SOCKET"])
        return try await runToEnd(
            "/bin/sh",
            ["-c", "{ sleep \(pause); \(script); } | /usr/bin/nc -U \"$1\"", "sh", socket],
            environment: environment
        ).output
    }

    @Test func helperThatWritesLateIsStillHeard() async throws {
        let session = server.register { _ in .text("late") }
        let token = try #require(session.environment["DRAKKAR_ASKPASS_TOKEN"])
        // The server reads before the helper wrote anything, then gets the request in pieces.
        let reply = try await send(["\(token)", "\\0\\0Password: \\0"], pause: "0.4", with: session)
        #expect(reply == "ylate")
        session.end()
    }

    @Test func unknownTokenIsRefusedBeforeTheRest() async throws {
        let session = server.register { _ in .text("x") }
        let reply = try await send(["not-a-token\\0"], pause: "0", with: session)
        #expect(reply == "n")
        session.end()
    }

    @Test func overlongPromptIsRefused() async throws {
        let called = Mutex(false)
        let session = server.register { _ in
            called.withLock { $0 = true }
            return .text("x")
        }
        let reply = try await ask(String(repeating: "x", count: AskpassServer.textLimit + 1), with: session)
        #expect(reply.status == 1)
        #expect(!called.withLock { $0 })
        session.end()
    }

    @Test func dismissedPromptFailsTheHelper() async throws {
        let session = server.register { _ in .cancel }
        let reply = try await ask("Verification code: ", with: session)
        #expect(reply.status == 1 && reply.output.isEmpty)
        #expect(session.promptCancelled)
        session.end()
    }

    @Test func dismissingStopsSSHBeforeItGetsTheRefusal() async throws {
        let events = Mutex<[String]>([])
        let asked = Mutex(0)
        let session = server.register { _ in
            asked.withLock { $0 += 1 }
            return .cancel
        }
        session.onCancel {
            try? await Task.sleep(for: .milliseconds(200))
            events.withLock { $0.append("stopped") }
        }
        let first = try await ask("deno@box's password: ", with: session)
        events.withLock { $0.append("refused") }
        #expect(first.status == 1)
        #expect(events.withLock { $0 } == ["stopped", "refused"])
        // ssh would take the refusal for an empty password and ask again: the window does not come back.
        let second = try await ask("deno@box's password: ", with: session)
        #expect(second.status == 1)
        #expect(asked.withLock { $0 } == 1)
        session.end()
    }

    @Test func hintComesWithThePrompt() async throws {
        let kinds = Mutex<[AskpassPrompt.Kind]>([])
        let session = server.register { prompt in
            kinds.withLock { $0.append(prompt.kind) }
            return .text("yes")
        }
        _ = try await ask("Allow use of key?", with: session, hint: "confirm")
        #expect(kinds.withLock { $0 } == [.confirmation])
        session.end()
    }

    @Test func promptOfAnEndedSessionGetsNoHandler() async throws {
        let called = Mutex(false)
        let session = server.register { _ in
            called.withLock { $0 = true }
            return .text("x")
        }
        session.end()
        let reply = try await ask("Password:", with: session)
        #expect(reply.status == 1)
        #expect(!called.withLock { $0 })
    }

    @Test func endingTheSessionTakesDownItsPrompt() async throws {
        let (shown, show) = AsyncStream.makeStream(of: Void.self)
        let (dismissed, dismiss) = AsyncStream.makeStream(of: Void.self)
        let session = server.register { _ in
            show.yield()
            // Waits like a sheet on screen, until the prompt is taken down.
            try? await Task.sleep(for: .seconds(3600))
            dismiss.yield()
            return .cancel
        }
        async let reply = ask("Password:", with: session)
        for await _ in shown { break }
        session.end()
        for await _ in dismissed { break }
        #expect(try await reply.status == 1)
        // The prompt went away with ssh: that is not the user's choice.
        #expect(!session.promptCancelled)
    }

    @Test func stoppingRemovesOnlyItsOwnSocket() async throws {
        let path = folder.directory.file(AskpassServer.socketName)
        try FileManager.default.removeItem(atPath: path)
        try Data("another's".utf8).write(to: URL(filePath: path))
        await server.stop()
        #expect(FileManager.default.fileExists(atPath: path))
        let other = try AskpassServer.start(in: folder.directory)
        await other.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func stoppingRemovesTheHelperAndLeavesTheFolderEmpty() async throws {
        await server.stop()
        #expect(!FileManager.default.fileExists(atPath: folder.directory.file(AskpassServer.helperName)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.directory.path).isEmpty)
        #expect(folder.directory.removeIfEmpty())
        #expect(!FileManager.default.fileExists(atPath: folder.directory.path))
    }

    @Test func helperAndSocketAreTheUsersOnly() throws {
        let helper = try FileManager.default.attributesOfItem(atPath: folder.directory.file(AskpassServer.helperName))
        let socket = try FileManager.default.attributesOfItem(atPath: folder.directory.file(AskpassServer.socketName))
        #expect((helper[.posixPermissions] as? Int) == 0o700)
        #expect((socket[.posixPermissions] as? Int) == 0o600)
    }
}

struct PrivateDirectoryTests {
    @Test func makesAFolderOnlyTheUserEnters() throws {
        let folder = try ShortDirectory()
        let mode = try FileManager.default.attributesOfItem(atPath: folder.directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        // Opened again, it is the same folder.
        #expect(try PrivateDirectory.prepare(folder.directory.path) == folder.directory)
    }

    @Test func tightensAFolderOpenToOthers() throws {
        let folder = try ShortDirectory()
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.directory.path)
        _ = try PrivateDirectory.prepare(folder.directory.path)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func aFolderWithAControlSocketLeftStays() throws {
        let folder = try ShortDirectory()
        try Data().write(to: URL(filePath: folder.directory.file("cm0123456789abcdef")))
        #expect(!folder.directory.removeIfEmpty())
        #expect(FileManager.default.fileExists(atPath: folder.directory.path))
    }

    @Test func refusesALinkAndALongPath() throws {
        let folder = try ShortDirectory()
        let link = folder.directory.file("link")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder.directory.path)
        #expect(throws: SSHError.unsafeDirectory(link)) { try PrivateDirectory.prepare(link) }
        let long = "/tmp/" + String(repeating: "x", count: 80)
        #expect(throws: SSHError.socketPathTooLong(long)) { try PrivateDirectory.prepare(long) }
    }
}
