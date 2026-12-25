import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// Holds callers until it is opened.
private actor Gate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if open { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func release() {
        open = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

@Suite("Hook server copies", .hangGuard)
struct CopyServerTests {
    private func post(_ url: URL, body: String) async throws -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("t0k", forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue("pane-1", forHTTPHeaderField: "X-Drakkar-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let (_, response) = try await URLSession(configuration: configuration).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test("Copies that fill their pool refuse one more with 503, while /hook and the old /flow still answer")
    func separatePool() async throws {
        let receiver = RecordingHookReceiver()
        let gate = Gate()
        receiver.fill.withLock {
            $0 = { _ in
                await gate.wait()
                return true
            }
        }
        let server = LocalHookServer(
            receiver: receiver,
            token: "t0k",
            limits: HookLimits(generalConnections: 4, longRequests: 2)
        )
        let endpoint = try await server.start()
        let copyURL = endpoint.url.deletingLastPathComponent().appending(path: "copy")
        let copy = #"{"copy":"/tmp/agent-a1"}"#
        let first = Task { try await post(copyURL, body: copy) }
        let second = Task { try await post(copyURL, body: copy) }
        #expect(await eventually { server.openLongRequests == 2 })
        // Both moved out of the general pool once their heads were read.
        #expect(await eventually { server.openConnections == 0 })

        #expect(try await post(copyURL, body: copy) == 503)
        let stop =
            #"{"hook_event_name":"Stop","session_id":"1b6e0006-4c2d-4e8f-9a1b-2c3d4e5f6a7b","stop_hook_active":false}"#
        let flowURL = try #require(
            URL(string: HookRoute.flow.url(besideHookURL: endpoint.url.absoluteString) + "?line=tests&check=c0&limit=5")
        )
        for _ in 0..<3 {
            #expect(try await post(endpoint.url, body: stop) == 200)
            #expect(try await post(flowURL, body: stop) == 200)
        }

        await gate.release()
        #expect(try await first.value == 200)
        #expect(try await second.value == 200)
        #expect(await eventually { server.openLongRequests == 0 })
        await server.stop()
    }
}
