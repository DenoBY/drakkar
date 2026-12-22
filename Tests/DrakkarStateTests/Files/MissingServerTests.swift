import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A pyright that is missing until `install()`; starting it fails, which is enough to see a start.
final class InstallableServer: LanguageServerProvider, Sendable {
    private let installed = Mutex(false)
    let starts = Mutex(0)

    func install() { installed.withLock { $0 = true } }

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        installed.withLock { $0 }
            ? .available(language: "python", executable: "/opt/homebrew/bin/pyright-langserver")
            : .notInstalled(language: "python", message: "pyright-langserver not installed — run: brew install pyright")
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        starts.withLock { $0 += 1 }
        throw LSPError.noServer("test")
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {}
    func stopServers(in copy: String) async {}
}

/// A pyright found only in the copies `installed` names, as a command with `${ROOT}` finds it in the copy's own
/// folder; starting it fails, which is enough to see a start.
final class CopyLocalServer: LanguageServerProvider, Sendable {
    let installed: Set<String>
    let starts = Mutex(0)

    init(installedIn copies: Set<String>) {
        installed = copies
    }

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { "python" }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        installed.contains(copy)
            ? .available(language: "python", executable: "\(copy)/.venv/bin/pyright-langserver")
            : .notInstalled(language: "python", message: "pyright-langserver not installed — run: brew install pyright")
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        starts.withLock { $0 += 1 }
        throw LSPError.noServer("test")
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {}
    func stopServers(in copy: String) async {}
}

/// Finds nothing until the test hands it a scan.
final class FakeScanner: LanguageServerScanning, Sendable {
    let found = Mutex<[String: String]>([:])
    var userConfigPath: String { "/tmp/lsp.json" }
    func scan() async -> LanguageServerScan {
        let entries = LanguageServerCatalog.entries(builtIn: BuiltInLanguageServers.file, user: nil)
        return LanguageServerScan(entries: entries, found: found.withLock { $0 }, homeDirectory: "/Users/me")
    }
    func createUserConfigIfMissing() async throws {}
}

@MainActor
@Suite("Missing language servers")
struct MissingServerTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    @Test("A server installed after the file opened starts on the next look, once")
    func recheckStartsInstalledServer() async {
        let project = await harness.open()
        project.allowLanguageServers()
        let server = InstallableServer()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in server })
        )
        files.put(project.main.path.appending(path: "a.py"), "x = 1\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageServer.status.isNotInstalled })
        store.languages.recheckMissingServers()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(document.languageServer.status.isNotInstalled)
        server.install()
        store.languages.recheckMissingServers()
        store.languages.recheckMissingServers()
        #expect(
            await eventually { !document.languageServer.status.isNotInstalled && server.starts.withLock { $0 } > 0 }
        )
        try? await Task.sleep(for: .milliseconds(50))
        #expect(server.starts.withLock { $0 } == 1)
    }

    @Test("Review looks for a language's server in each copy: one copy's server is not another's")
    func reviewAvailabilityPerCopy() async {
        let project = await harness.open()
        project.allowLanguageServers()
        let main = project.main.path
        let other = main.deletingLastPathComponent().appending(path: "ws-1", directoryHint: .isDirectory)
        let server = CopyLocalServer(installedIn: [ReviewedFile(copy: main, path: "a.py", text: "").serverCopy])
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in server })
        )

        await store.languages.holdInReview(ReviewedFile(copy: main, path: "a.py", text: "x = 1\n"))
        #expect(!store.languages.reviewServerStatus.isNotInstalled)
        #expect(server.starts.withLock { $0 } == 1)

        await store.languages.holdInReview(ReviewedFile(copy: other, path: "a.py", text: "x = 1\n"))
        #expect(store.languages.reviewServerStatus.isNotInstalled)
        #expect(server.starts.withLock { $0 } == 1)

        await store.languages.holdInReview(ReviewedFile(copy: main, path: "b.py", text: "y = 2\n"))
        #expect(!store.languages.reviewServerStatus.isNotInstalled)
        #expect(server.starts.withLock { $0 } == 2)
    }

    @Test("Languages: Check again names itself; a found server clears the install note")
    func languagesStore() async {
        let scanner = FakeScanner()
        let store = LanguageServersStore(scanner: scanner)
        #expect(store.summary.isEmpty)
        store.check()
        #expect(await eventually { !store.listings.isEmpty })
        #expect(store.summary.hasSuffix("checked when this page opened"))
        store.installing = LanguageServersStore.InstallNote(language: "java", project: "drakkar")
        store.check(onRequest: true)
        #expect(await eventually { store.summary.hasPrefix("Checked just now") })
        #expect(store.installing != nil)
        scanner.found.withLock { $0["java"] = "/opt/homebrew/bin/jdtls" }
        store.check()
        #expect(await eventually { store.installing == nil })
        store.query = "jdtls"
        #expect(store.groups.map(\.group) == [.installed])
    }
}

extension LanguageStatus {
    fileprivate var isNotInstalled: Bool {
        if case .notInstalled = self { return true }
        return false
    }
}
