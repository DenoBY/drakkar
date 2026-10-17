import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Hook server after a failure", .timeLimit(.minutes(1)))
struct HookServerRelistenTests {
    @Test("A listener that fails binds its port again, so the URL agents run with keeps working")
    func relistensOnSamePort() async throws {
        let server = LocalHookServer(token: "t0k", timing: HookServerTiming(relistenDelays: [.milliseconds(20)]))
        let endpoint = try await server.start()
        let failed = try #require(await server.listenerID)
        await server.listenerFailed(failed, reason: "test")
        #expect(await server.listenerID != nil)
        #expect(try await server.start() == endpoint)
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"hook_event_name":"Stop","session_id":"s-1"}"#.utf8)
        request.setValue("t0k", forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue("pane-1", forHTTPHeaderField: "X-Drakkar-Agent")
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        await server.stop()
    }

    @Test("A port that cannot be had back is reported; the next start listens on a new port")
    func reportsLostPort() async throws {
        // No attempts to bind the same port again: the failure is final at once.
        let server = LocalHookServer(token: "t0k", timing: HookServerTiming(relistenDelays: []))
        _ = try await server.start()
        var outages = server.outages.makeAsyncIterator()
        let failed = try #require(await server.listenerID)
        await server.listenerFailed(failed, reason: "test")
        #expect(await server.listenerID == nil)
        #expect(await outages.next() != nil)
        let again = try await server.start()
        #expect(await server.listenerID != nil)
        var request = URLRequest(url: again.url)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"hook_event_name":"Stop","session_id":"s-1"}"#.utf8)
        request.setValue("t0k", forHTTPHeaderField: "X-Drakkar-Token")
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        await server.stop()
    }
}
