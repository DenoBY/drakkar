import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// The hook bodies of an agent, as Claude Code posts them.
enum TestHooks {
    static func body(_ name: String, session: String, _ extra: String = "") -> String {
        #"{"session_id":"\#(session)","cwd":"/p","hook_event_name":"\#(name)"\#(extra)}"#
    }

    static func request(_ name: String, agent: String, session: String, _ extra: String = "") -> HookRequest {
        HookRequest(route: .hook, agentID: agent, body: Array(body(name, session: session, extra).utf8))
    }
}

/// `notices.*` and the `notices` topic: what an agent did while no client looked, the same on every host.
extension HostSuites.HostConformanceTests {
    static let firstSession = "33333333-3333-4333-8333-333333333333"
    static let secondSession = "44444444-4444-4444-8444-444444444444"

    /// Posts a hook of an agent to the host as the agent on its machine does: to the engine here, to the daemon's
    /// hook port on a Linux machine.
    func postHook(_ name: String, agent: String, session: String, _ extra: String = "", to host: any HostUnderTest)
        async throws
    {
        switch host {
        case let local as InProcessHost:
            _ = await local.engine.receiveHook(TestHooks.request(name, agent: agent, session: session, extra))
        case let linux as FreshLinuxHost:
            let home = linux.home
            let endpoint = try JSONDecoder().decode(
                HostSuites.HostDaemonTests.Endpoint.self,
                from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
            )
            let body = TestHooks.body(name, session: session, extra)
            let headers = "X-Drakkar-Token: \(endpoint.token)\\r\\nX-Drakkar-Agent: \(agent)"
            // curl where the machine has it, as the fixtures' servers; bash's /dev/tcp where it has none, as the
            // swift image Linux runs the tests in.
            let status = try await home.run(
                "if command -v curl >/dev/null; then printf '%s' '\(body)' | curl -s -o /dev/null -w '%{http_code}' "
                    + "-H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: \(agent)' --data-binary @- "
                    + "http://127.0.0.1:\(endpoint.port)/hook; else HOOK_BODY='\(body)' LC_ALL=C bash -c '"
                    + "exec 3<>/dev/tcp/127.0.0.1/\(endpoint.port) && printf \"POST /hook HTTP/1.1\\r\\nHost: 127.0.0.1"
                    + "\\r\\n\(headers)\\r\\nContent-Length: %d\\r\\nConnection: close\\r\\n\\r\\n%s\" "
                    + "\"${#HOOK_BODY}\" \"$HOOK_BODY\" >&3 && read -r _ code _ <&3 && printf %s \"$code\"'; fi"
            )
            #expect(status.output == "200", "\(status.errors)")
        default:
            Issue.record("No hooks for \(host)")
        }
    }

    /// The agents of the tests: one done, one waiting for the user.
    func leaveNotices(on host: any HostUnderTest) async throws {
        try await postHook("UserPromptSubmit", agent: "pane-1", session: Self.firstSession, to: host)
        try await postHook(
            "Stop",
            agent: "pane-1",
            session: Self.firstSession,
            #","last_assistant_message":"All done.""#,
            to: host
        )
        try await postHook(
            "PermissionRequest",
            agent: "pane-2",
            session: Self.secondSession,
            #","tool_name":"Bash","tool_input":{"command":"make"}"#,
            to: host
        )
    }

    @Test(arguments: HostKind.allCases)
    func noticesWaitForAClientAndADismissalReachesTheOthers(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = client(of: host)
            try await first.connect(over: try await host.connect())
            let second = client(of: host)
            try await second.connect(over: try await host.connect())
            try await leaveNotices(on: host)

            let page = try await HostNotices(client: first).list(after: nil)
            #expect(page.complete)
            #expect(page.notices.map(\.kind) == [.done, .needsYou])
            #expect(page.notices.first?.body == "All done.")
            #expect(page.notices.first?.agentID == "pane-1")
            #expect(page.notices.last?.ask != nil)
            #expect(page.summary == NoticeSummary(events: 2, waiting: 1))

            var deliveries = await second.events([.notices]).makeAsyncIterator()
            guard case .snapshot(_, let snapshots) = try await deliveries.next() else {
                Issue.record("No snapshot first")
                return
            }
            #expect(try snapshots.first?.payload.decode(NoticesPage.self).notices == page.notices)

            let done = try #require(page.notices.first)
            try await HostNotices(client: first).dismiss([done.id])
            guard case .event(let event) = try await deliveries.next() else {
                Issue.record("No event of the dismissal")
                return
            }
            let change = try event.payload.decode(NoticeChange.self)
            #expect(change == .dismissed(ids: [done.id], seq: page.position.seq + 1))
            let after = try await HostNotices(client: second).list(after: page.position)
            #expect(!after.complete)
            #expect(after.dismissed == [done.id])
            #expect(after.notices.isEmpty)
            // A repeat finds it gone.
            try await HostNotices(client: second).dismiss([done.id])
            #expect(try await HostNotices(client: second).list(after: nil).notices.map(\.kind) == [.needsYou])

            // The agent answered in its terminal: its question is over on every client.
            try await postHook(
                "PostToolUse",
                agent: "pane-2",
                session: Self.secondSession,
                #","tool_name":"Bash""#,
                to: host
            )
            guard case .event(let answered) = try await deliveries.next() else {
                Issue.record("No event of the answer")
                return
            }
            guard case .dismissed = try answered.payload.decode(NoticeChange.self) else {
                Issue.record("Not a dismissal: \(answered)")
                return
            }
            #expect(try await HostNotices(client: first).list(after: nil).notices.isEmpty)
        }
    }

    @Test(arguments: HostKind.allCases)
    func noticesOutliveTheHost(kind: HostKind) async throws {
        switch kind {
        case .inProcess:
            let folder = try LocalDisk().makeFolder(named: "drakkar-notices")
            defer { try? FileManager.default.removeItem(at: folder) }
            var before: NoticesPage?
            do {
                let host = InProcessHost(storage: .inFolder(folder, log: DrakkarLog.silent))
                try await leaveNotices(on: host)
                before = try await page(of: host)
            }
            let again = InProcessHost(storage: .inFolder(folder, log: DrakkarLog.silent))
            #expect(try await page(of: again) == before)
        case .linuxStdio:
            try await kind.withFreshHost { host, _ in
                let linux = try #require(host as? FreshLinuxHost)
                // The daemon starts with the first connection, and writes its hook port then.
                let before = try await page(of: host)
                #expect(before.notices.isEmpty)
                try await leaveNotices(on: host)
                let left = try await page(of: host)
                try await linux.home.shutDown()
                #expect(try await page(of: host) == left)
                #expect(left.notices.count == 2)
            }
        }
    }

    private func page(of host: any HostUnderTest) async throws -> NoticesPage {
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        defer { Task { await client.disconnect() } }
        return try await HostNotices(client: client).list(after: nil)
    }
}
