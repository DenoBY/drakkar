import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Language servers whose stop waits for the test, telling when it began.
final class HeldStopServers: LanguageServerProvider {
    /// Opens once the stop began.
    let stopping = Latch()
    /// Lets the stop end.
    let release = Latch()

    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { nil }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        .unsupported
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        throw LSPError.noServer("none")
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {
        stopping.open()
        await release.wait()
    }
    func stopServers(in copy: String) async {}
}

/// The language servers of a place's files once its server is reached through a new client.
@MainActor
@Suite(.hangGuard)
struct LanguageServersTakeTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    @Test("Servers taken over a new client serve a tab opened while the old ones stop, not the old ones")
    func takenServersServeWhileTheOldStop() async {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        let old = HeldStopServers()
        store.languages.languageServers = old
        let next = HeldStopServers()
        next.release.open()
        let taking = Task {
            await store.languages.take(FilesServices(files: files, languageServers: { _ in next }))
        }
        await old.stopping.wait()

        #expect(store.languages.servers as AnyObject === next)
        old.release.open()
        await taking.value
    }
}
