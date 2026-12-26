import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

#if DEBUG
    @Suite("The proxy checked for every agent")
    struct MacAgentProxyCheckTests {
        private func check(answering: @escaping @Sendable (String) -> Int32) async -> (AgentProxyCheck, [String]) {
            let asked = Mutex<[String]>([])
            let runner = FakeProcessRunner { request in
                let url = request.arguments.last ?? ""
                asked.withLock { $0.append(url) }
                return ProcessResult(status: answering(url), stdout: Data("0 200 0.1".utf8), stderr: Data())
            }
            let result = await MacAgentProxy.check(nil, for: [ClaudeAgent(), FakeAgent()], runner: runner)
            return (result, asked.withLock { $0 })
        }

        @Test("Each agent's host is asked; the first one not reached is the answer")
        func everyAgentsHost() async {
            let (reached, asked) = await check { _ in 0 }
            #expect(reached.words() == "Reaches api.anthropic.com and fake.example directly")
            #expect(asked == ["https://api.anthropic.com/", "https://fake.example/"])

            let (second, _) = await check { $0.contains("fake.example") ? 7 : 0 }
            #expect(second == .unreachable(endpoint: "fake.example:443"))

            let (first, askedOnce) = await check { _ in 7 }
            #expect(first == .unreachable(endpoint: "api.anthropic.com:443"))
            #expect(askedOnce.count == 1)
        }
    }
#endif
