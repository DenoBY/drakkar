#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import Foundation

    /// Claude Code in a pane that waits at `/ask` of its machine's hook server, and one who may answer it.
    package struct ClaudeAskOverHTTP: Sendable {
        private static let pane = "pane-asks"
        private static let session = "1b6e0010-4c2d-4e8f-9a1b-2c3d4e5f6a7b"
        private static let body =
            #"{"hook_event_name":"PermissionRequest","session_id":"\#(session)","tool_name":"Bash","tool_input":{"command":"ls"}}"#

        private let responder: HostClient

        package init(on engine: HostEngine) async throws {
            _ = await engine.receiveHook(
                AgentUnderTest.claude.request(.sessionStarted, session: Self.session, pane: Self.pane)
            )
            responder = HostClient(
                identity: HostClient.Identity(
                    build: engine.identity.build,
                    client: ClientInfo(kind: .mac, id: "asks", name: "Asks"),
                    requiresExactBuild: true
                )
            )
            _ = try await responder.connect(over: await engine.connectInMemory(as: .responder))
        }

        package func bytes(token: String) -> [UInt8] {
            let lines = [
                "POST \(HookRoute.ask.rawValue) HTTP/1.1", "Host: 127.0.0.1", "\(HookHeader.token): \(token)",
                "\(HookHeader.agent): \(Self.pane)", "Content-Length: \(Self.body.utf8.count)",
            ]
            return Array((lines.joined(separator: "\r\n") + "\r\n\r\n" + Self.body).utf8)
        }

        package func pending() async throws -> [PendingAsk] {
            var deliveries = await responder.events([.pendingAsks]).makeAsyncIterator()
            guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
            return try snapshots.first?.payload.decode([PendingAsk].self) ?? []
        }

        package func allow(_ ask: PendingAsk) async throws -> PendingAskOutcome {
            try await responder.call(.agentAnswerAsk, PendingAskAnswerParams(id: ask.id, answer: .allow))
        }
    }
#endif
