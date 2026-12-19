import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

private let testSession = "1b6e0004-4c2d-4e8f-9a1b-2c3d4e5f6a7b"

/// `POST /reports`: the agent's `Stop` hook waits there for reports of the workspaces it created.
@Suite("Workspace reports route", .hangGuard)
struct WorkspaceReportsRouteTests {
    /// A provider that holds its waits until ``release()`` and counts those cancelled.
    private final class HeldReports: Sendable {
        let released = Mutex(false)
        let cancelled = Mutex(0)
        let asked = Mutex<[String]>([])
        /// What each answer learned: whether it went out.
        let settled = Mutex<[Bool]>([])

        func release() {
            released.withLock { $0 = true }
        }

        func wait(_ agentID: String) async -> WorkspaceReportsAnswer? {
            asked.withLock { $0.append(agentID) }
            while !released.withLock({ $0 }) {
                try? await Task.sleep(for: .milliseconds(10))
                if Task.isCancelled {
                    cancelled.withLock { $0 += 1 }
                    return nil
                }
            }
            return answer()
        }

        func answer() -> WorkspaceReportsAnswer {
            WorkspaceReportsAnswer(text: "Workspace cart finished:\nDone.") { sent in
                self.settled.withLock { $0.append(sent) }
            }
        }
    }

    private func post(
        to endpoint: HookEndpoint,
        route: HookRoute = .reports,
        agent: String? = "pane-1",
        session: URLSession = .shared
    ) async throws -> (Int, String) {
        var request = URLRequest(
            url: endpoint.url.deletingLastPathComponent().appending(path: route.rawValue.dropFirst())
        )
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"hook_event_name":"Stop","session_id":"\#(testSession)"}"#.utf8)
        request.setValue("t0k", forHTTPHeaderField: "X-Drakkar-Token")
        request.setValue(agent, forHTTPHeaderField: "X-Drakkar-Agent")
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(bytes: data, encoding: .utf8) ?? "")
    }

    @Test("Reports come back as text; an agent with none, or a request without a pane, gets an empty reply")
    func immediateAnswers() async throws {
        let held = HeldReports()
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            workspaceReports: { agentID in
                held.asked.withLock { $0.append(agentID) }
                return agentID == "pane-1" ? held.answer() : nil
            }
        )
        let endpoint = try await server.start()
        #expect(try await post(to: endpoint) == (200, "Workspace cart finished:\nDone."))
        #expect(await eventually { held.settled.withLock { $0 } == [true] })
        #expect(try await post(to: endpoint, agent: "pane-2") == (200, ""))
        #expect(try await post(to: endpoint, agent: nil) == (200, ""))
        #expect(held.asked.withLock { $0 } == ["pane-1", "pane-2"])
        await server.stop()
    }

    @Test("A held wait answers once its reports are in, and takes no slot that hooks or flow checks need")
    func heldWait() async throws {
        let held = HeldReports()
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            limits: HookLimits(generalConnections: 2, longRequests: 1, reportWaits: 2),
            workspaceReports: { await held.wait($0) }
        )
        let endpoint = try await server.start()
        let first = Task { try await post(to: endpoint) }
        let second = Task { try await post(to: endpoint, agent: "pane-2") }
        #expect(await eventually { server.openReportWaits == 2 })
        // A third wait finds the pool full.
        #expect(try await post(to: endpoint, agent: "pane-3").0 == 503)
        // The general pool is free: hooks still get through, one after another.
        for _ in 0..<3 {
            #expect(try await post(to: endpoint, route: .hook).0 == 200)
        }
        #expect(server.openLongRequests == 0)
        held.release()
        #expect(try await first.value == (200, "Workspace cart finished:\nDone."))
        #expect(try await second.value == (200, "Workspace cart finished:\nDone."))
        #expect(await eventually { server.openReportWaits == 0 })
        #expect(await eventually { held.settled.withLock { $0 } == [true, true] })
        await server.stop()
    }

    @Test("A caller that hangs up ends its wait")
    func hangUp() async throws {
        let held = HeldReports()
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            workspaceReports: { await held.wait($0) }
        )
        let endpoint = try await server.start()
        let session = URLSession(configuration: .ephemeral)
        let request = Task { try await post(to: endpoint, session: session) }
        #expect(await eventually { held.asked.withLock { $0.count } == 1 })
        request.cancel()
        session.invalidateAndCancel()
        #expect(await eventually { held.cancelled.withLock { $0 } == 1 })
        #expect(await eventually { server.openReportWaits == 0 })
        await server.stop()
    }

    @Test("At its deadline a wait gets an empty reply; reports that come after it are not sent")
    func deadline() async throws {
        let held = HeldReports()
        let answersLate = Mutex(false)
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            timing: HookServerTiming(reportWait: .milliseconds(300)),
            workspaceReports: { agentID in
                guard answersLate.withLock({ $0 }) else { return await held.wait(agentID) }
                await pauseThroughCancellation(for: .milliseconds(600))
                return held.answer()
            }
        )
        let endpoint = try await server.start()
        #expect(try await post(to: endpoint) == (200, ""))
        #expect(await eventually { held.cancelled.withLock { $0 } == 1 })

        answersLate.withLock { $0 = true }
        #expect(try await post(to: endpoint) == (200, ""))
        #expect(await eventually { held.settled.withLock { $0 } == [false] })
        await server.stop()
    }

    @Test("The Stop command wakes the agent with the reports on stderr and exit 2; with none it exits 0 silently")
    func stopCommand() async throws {
        let held = HeldReports()
        let server = LocalHookServer(
            receiver: RecordingHookReceiver(),
            token: "t0k",
            workspaceReports: { agentID in
                agentID == "pane-1" ? held.answer() : nil
            }
        )
        let endpoint = try await server.start()
        func run(agent: String, url: String = endpoint.url.absoluteString) async throws -> ProcessResult {
            try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: ["-c", HookSettings.reportsCommand],
                    environment: [
                        "DRAKKAR_HOOK_URL": url,
                        "DRAKKAR_TOKEN": "t0k",
                        "DRAKKAR_AGENT_ID": agent,
                        "NO_PROXY": "127.0.0.1,localhost",
                        "no_proxy": "127.0.0.1,localhost",
                    ],
                    input: Data(#"{"hook_event_name":"Stop","session_id":"\#(testSession)"}"#.utf8)
                )
            )
        }
        let woken = try await run(agent: "pane-1")
        #expect(woken.status == 2)
        #expect(String(bytes: woken.stderr, encoding: .utf8) == "Workspace cart finished:\nDone.\n")
        #expect(woken.stdout.isEmpty)
        let none = try await run(agent: "pane-2")
        #expect(none.status == 0)
        #expect(none.stderr.isEmpty)
        await server.stop()
        // Drakkar gone: curl fails, and the agent is not woken.
        let gone = try await run(agent: "pane-1")
        #expect(gone.status == 0)
        #expect(gone.stderr.isEmpty)
        #expect(try await run(agent: "pane-1", url: "").status == 0)
    }
}

private func pauseThroughCancellation(for delay: DispatchTimeInterval) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { continuation.resume() }
    }
}
