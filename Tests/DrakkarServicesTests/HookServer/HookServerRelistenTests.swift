import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

private let testSession = "1b6e0007-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

@Suite("Hook server after a failure", .hangGuard)
struct HookServerRelistenTests {
    @Test("A listener that fails binds its port again, so the URL agents run with keeps working")
    func relistensOnSamePort() async throws {
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            // The system lets go of the port some time after the cancel.
            relistenDelays: Array(repeating: .milliseconds(20), count: 200)
        )
        let endpoint = try await server.start()
        let failed = try #require(await server.listenerID)
        await server.listenerFailed(failed, error: POSIXError(.ECONNABORTED))
        #expect(await server.listenerID != nil)
        #expect(try await server.start() == endpoint)
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"hook_event_name":"Stop","session_id":"\#(testSession)"}"#.utf8)
        request.setValue("t0k", forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue("pane-1", forHTTPHeaderField: "X-Drakkar-Agent")
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        await server.stop()
    }

    @Test("A port that cannot be had back is reported; the next start listens on a new port")
    func reportsLostPort() async throws {
        // No attempts to bind the same port again: the failure is final at once.
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            relistenDelays: []
        )
        _ = try await server.start()
        var outages = server.outages.makeAsyncIterator()
        let failed = try #require(await server.listenerID)
        await server.listenerFailed(failed, error: POSIXError(.ECONNABORTED))
        #expect(await server.listenerID == nil)
        #expect(await outages.next() != nil)
        let again = try await server.listenAgain()
        #expect(await server.listenerID != nil)
        #expect(again.token != "t0k")
        #expect(try await server.start() == again)
        #expect(try await post(to: again.url, token: again.token) == 200)
        // Agents started before keep the old token: it no longer counts.
        #expect(try await post(to: again.url, token: "t0k") != 200)
        await server.stop()
    }

    /// Posts a Stop hook and returns the status code.
    private func post(to url: URL, token: String) async throws -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"hook_event_name":"Stop","session_id":"\#(testSession)"}"#.utf8)
        request.setValue(token, forHTTPHeaderField: "X-Drakkar-Token")
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
    }
}
