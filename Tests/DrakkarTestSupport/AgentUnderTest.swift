import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

package struct AgentUnderTest: Sendable, CustomTestStringConvertible {
    package enum Moment: Sendable {
        case sessionStarted
        case prompt(String)
        case asksUser
        case turnEnded(String)
        case hitLimit
        case sessionEnded
        case edits(String)
    }

    package let kind: AgentKind
    private let hook: @Sendable (Moment, _ session: String) -> JSONValue
    private let line: @Sendable (AgentUsage) -> JSONValue
    private let refusal: String
    private let ownAdapters: @Sendable () -> [any HostAgentAdapter]

    package var testDescription: String { kind.name }

    #if DEBUG
        package static let all = [claude, fake]
    #else
        package static let all = [claude]
    #endif

    package func hook(_ moment: Moment, session: String) -> [UInt8] { Self.bytes(hook(moment, session)) }

    package func statusLine(_ usage: AgentUsage) -> [UInt8] { Self.bytes(line(usage)) }

    package func request(_ moment: Moment, session: String, pane: String?) -> HookRequest {
        HookRequest(route: .hook, agent: kind, agentID: pane, body: hook(moment, session: session))
    }

    package func request(_ usage: AgentUsage, pane: String?) -> HookRequest {
        HookRequest(route: .statusLine, agent: kind, agentID: pane, body: statusLine(usage))
    }

    package func refusalReason(in answer: HookAnswer) -> String? {
        let output = try? JSONDecoder().decode(JSONValue.self, from: Data(answer.body))
        return output?.value(atPath: refusal)?.stringValue
    }

    package func adapters(claude: ClaudeFolders, registry: AgentRegistry? = nil) -> HostAgentAdapters {
        HostAgentAdapters([ClaudeHostAdapter(folders: claude)] + ownAdapters(), registry: registry)
    }

    /// The same agent on a machine that has `others` too.
    package func beside(_ others: any HostAgentAdapter...) -> AgentUnderTest {
        AgentUnderTest(kind: kind, hook: hook, line: line, refusal: refusal) { [ownAdapters] in ownAdapters() + others }
    }

    private static func bytes(_ value: JSONValue) -> [UInt8] {
        (try? JSONEncoder().encode(value)).map { [UInt8]($0) } ?? []
    }

    private static func object(_ fields: [String: JSONValue?]) -> JSONValue {
        .object(fields.compactMapValues(\.self))
    }
}

extension AgentUnderTest {
    package static let claude = AgentUnderTest(
        kind: .claude,
        hook: { moment, session in
            var fields: [String: JSONValue] =
                switch moment {
                case .sessionStarted: ["hook_event_name": "SessionStart", "source": "startup"]
                case .prompt(let text): ["hook_event_name": "UserPromptSubmit", "prompt": .string(text)]
                case .asksUser:
                    [
                        "hook_event_name": "PermissionRequest", "tool_name": "Bash",
                        "tool_input": ["command": "ls"],
                    ]
                case .turnEnded(let message):
                    ["hook_event_name": "Stop", "last_assistant_message": .string(message)]
                case .hitLimit: ["hook_event_name": "StopFailure", "error": "rate_limit"]
                case .sessionEnded: ["hook_event_name": "SessionEnd", "reason": "exit"]
                case .edits(let file):
                    [
                        "hook_event_name": "PreToolUse", "tool_name": "Edit",
                        "tool_input": ["file_path": .string(file)],
                    ]
                }
            fields["session_id"] = .string(session)
            fields["cwd"] = "/p"
            return .object(fields)
        },
        line: { usage in
            object([
                "session_id": usage.sessionID.map(JSONValue.string),
                "model": usage.model.map { ["display_name": .string($0)] },
                "rate_limits": usage.fiveHour.map { limit in
                    [
                        "five_hour": object([
                            "used_percentage": .number(Double(limit.percent)),
                            "resets_at": limit.resetsAt.map { .number($0.timeIntervalSince1970) },
                        ])
                    ]
                },
            ])
        },
        refusal: "hookSpecificOutput.permissionDecisionReason",
        ownAdapters: { [] }
    )

    #if DEBUG
        package static let fake = fake()

        package static func fake(
            live: AsyncStream<AgentLiveNews>? = nil,
            liveStart: @escaping @Sendable (String, String) -> AsyncStream<AgentLiveNews>? = { _, _ in nil },
            typedAddress: @escaping @Sendable (String) -> String? = { _ in nil },
            summaries: [SessionSummary] = [],
            inbox: FakeInbox? = nil
        ) -> AgentUnderTest {
            AgentUnderTest(
                kind: .fake,
                hook: { moment, session in
                    var hook = FakeHook(moment: .opened, chat: session, folder: "/p")
                    switch moment {
                    case .sessionStarted: break
                    case .prompt(let text): (hook.moment, hook.text) = (.asked, text)
                    case .asksUser: hook.moment = .blocked
                    case .turnEnded(let message): (hook.moment, hook.text) = (.finished, message)
                    case .hitLimit: hook.moment = .spent
                    case .sessionEnded: hook.moment = .closed
                    case .edits(let file): (hook.moment, hook.files) = (.changing, [file])
                    }
                    return (try? JSONValue(encoding: hook)) ?? .null
                },
                line: { usage in
                    let line = FakeStatusLine(
                        chat: usage.sessionID,
                        engine: usage.model,
                        spent: usage.fiveHour?.percent,
                        resets: usage.fiveHour?.resetsAt?.timeIntervalSince1970
                    )
                    return (try? JSONValue(encoding: line)) ?? .null
                },
                refusal: "refused",
                ownAdapters: {
                    [
                        FakeHostAdapter(
                            live: live,
                            liveStart: liveStart,
                            typedAddress: typedAddress,
                            summaries: summaries,
                            inbox: inbox
                        )
                    ]
                }
            )
        }

        /// Codex beside Fake Agent, each with a queue of its own; without one, only its hooks.
        package static func codex(queue: CodexQueue? = nil) -> AgentUnderTest {
            AgentUnderTest(
                kind: .codex,
                hook: { moment, session in
                    var fields: [String: JSONValue] =
                        switch moment {
                        case .sessionStarted: ["hook_event_name": "SessionStart", "source": "startup"]
                        case .prompt(let text): ["hook_event_name": "UserPromptSubmit", "prompt": .string(text)]
                        case .turnEnded(let message):
                            ["hook_event_name": "Stop", "last_assistant_message": .string(message)]
                        case .sessionEnded: ["hook_event_name": "SessionEnd"]
                        case .asksUser, .hitLimit, .edits:
                            fatalError("Codex tells it otherwise than Claude Code's hooks do")
                        }
                    fields["session_id"] = .string(session)
                    fields["cwd"] = "/p"
                    return .object(fields)
                },
                line: { _ in .null },
                refusal: "",
                ownAdapters: { queue.map { [FakeHostAdapter(inbox: $0.inbox), $0.adapter] } ?? [] }
            )
        }

        package static func fakeEdit(of files: [String], session: String) -> [UInt8] {
            let hook = FakeHook(moment: .changing, chat: session, folder: "/p", files: files)
            return (try? JSONEncoder().encode(hook)).map { [UInt8]($0) } ?? []
        }
    #endif
}
