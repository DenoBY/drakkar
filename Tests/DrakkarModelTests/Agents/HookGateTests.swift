import DrakkarModel
import Testing

@Suite("What a hook server lets through by a request's head")
struct HookGateTests {
    private let gate = HookGate(token: "t0k", routes: HookRoute.withShim)

    private func check(
        _ target: String,
        method: String = "POST",
        token: String? = "t0k",
        kind: String? = nil,
        agentID: String? = "pane-1",
        gate: HookGate? = nil
    ) -> Result<HookAdmission, HookRefusal> {
        let headers = [
            HookHeader.token.lowercased(): token,
            HookHeader.agentKind.lowercased(): kind,
            HookHeader.agent.lowercased(): agentID,
        ]
        return (gate ?? self.gate).check(method: method, target: target) { headers[$0.lowercased()] ?? nil }
    }

    private func refusal(_ result: Result<HookAdmission, HookRefusal>) -> HookRefusal? {
        guard case .failure(let refusal) = result else { return nil }
        return refusal
    }

    @Test func everyRouteIsAdmittedWithItsPool() throws {
        let pools: [HookRoute: HookPool] = [
            .hook: .general, .statusLine: .general, .env: .general, .mcp: .tools, .flow: .long, .copy: .long,
            .reports: .reportWaits,
        ]
        #expect(Set(pools.keys) == Set(HookRoute.allCases))
        for (route, pool) in pools {
            let admission = try check(route.rawValue).get()
            #expect(admission == HookAdmission(route: route, agent: .defaultAgent, agentID: "pane-1"))
            #expect(admission.pool == pool)
        }
    }

    @Test func theQueryIsLeftOutOfTheRoute() throws {
        #expect(try check("/flow?line=tests&check=c0ffee&limit=5").get().route == .flow)
        #expect(HookRoute(target: "/hook?x=1") == .hook)
        #expect(HookRoute(target: "/hooks") == nil)
    }

    @Test func aMissingTokenIs403AndNotLogged() {
        let refused = refusal(check("/hook", token: nil))
        #expect(refused?.reason == .missingToken)
        #expect(refused?.status == .forbidden)
        #expect(refused?.logMessage == nil)
    }

    @Test func aWrongTokenIs403() {
        for token in ["wrong", "t0", "t0kk", ""] {
            let refused = refusal(check("/hook", token: token))
            #expect(refused?.reason == .wrongToken, "\(token)")
            #expect(refused?.status == .forbidden)
            #expect(refused?.logMessage != nil)
        }
    }

    @Test func anUnexpandedTokenIs403AndKeepsTheRouteAndAgent() {
        let refused = refusal(check("/mcp", token: "${DRAKKAR_TOKEN}", kind: AgentKind.claude.rawValue))
        #expect(refused == HookRefusal(reason: .unexpandedToken, route: .mcp, agent: .claude))
        #expect(refused?.status == .forbidden)
        #expect(refused?.logMessage?.hasPrefix("MCP request with an unexpanded token") == true)
        let hook = refusal(check("/hook", token: HookGate.unexpandedToken))
        #expect(hook?.route == .hook)
        #expect(hook?.logMessage?.hasPrefix("Hook request with an unexpanded token") == true)
    }

    @Test func aWrongTokenOnAnUnknownPathIs403Not404() {
        let refused = refusal(check("/elsewhere", token: "wrong"))
        #expect(refused?.reason == .wrongToken)
        #expect(refused?.route == nil)
        #expect(refused?.status == .forbidden)
    }

    @Test func anUnknownPathWithTheTokenIs404() {
        let refused = refusal(check("/elsewhere"))
        #expect(refused?.reason == .unknownRoute)
        #expect(refused?.status == .notFound)
        #expect(refused?.logMessage == nil)
    }

    @Test func aMethodOtherThanPOSTIs405WithAllowPOST() {
        for method in ["GET", "PUT", "post"] {
            let refused = refusal(check("/mcp", method: method))
            #expect(refused?.reason == .methodNotAllowed, "\(method)")
            #expect(refused?.status == .methodNotAllowed)
        }
        #expect(HookStatus.methodNotAllowed.allow == "POST")
        #expect(HookStatus.forbidden.allow == nil)
    }

    @Test func aMissingOrUnknownAgentKindIsTheDefaultAgent() throws {
        #expect(try check("/hook", kind: nil).get().agent == .defaultAgent)
        #expect(try check("/hook", kind: "codex").get().agent == .defaultAgent)
        #expect(try check("/hook", kind: AgentKind.claude.rawValue).get().agent == .claude)
    }

    @Test func aKindThatIsNoAgentIsTheDefaultAgent() throws {
        #expect(!AgentKind.shell.isAgent)
        #expect(try check("/hook", kind: AgentKind.shell.rawValue).get().agent == .defaultAgent)
        let refused = refusal(check("/mcp", token: HookGate.unexpandedToken, kind: AgentKind.shell.rawValue))
        #expect(refused?.agent == .defaultAgent)
    }

    @Test func anEmptyOrMissingAgentIDIsNil() throws {
        #expect(try check("/hook", agentID: "").get().agentID == nil)
        #expect(try check("/hook", agentID: nil).get().agentID == nil)
    }

    @Test func aMachineWithoutTheShimRefusesEnvWith404() throws {
        let server = HookGate(token: "t0k", routes: HookRoute.withoutShim)
        #expect(refusal(check("/env", gate: server))?.status == .notFound)
        #expect(try check("/env").get().route == .env)
        for route in HookRoute.allCases where route != .env {
            #expect(try check(route.rawValue, gate: server).get().route == route)
        }
    }

    @Test func aMadeTokenIs64HexDigitsAndNewEachTime() {
        let token = HookGate.makeToken()
        #expect(HookGate.isToken(token))
        #expect(token != HookGate.makeToken())
        #expect(!HookGate.isToken(String(token.dropLast())))
        #expect(!HookGate.isToken(token.uppercased()))
    }

    @Test func aFlowCallReadsItsLineCheckAndClampedLimit() throws {
        let call = try #require(FlowCheckCall(uri: "/flow?flow=old&line=tests&check=c0ffee&limit=0"))
        #expect(call == FlowCheckCall(line: "tests", check: "c0ffee", limit: .seconds(1)))
        #expect(call.deadline == .seconds(1) + FlowCheckCall.margin)
        let longest = FlowLine.maxTimeLimit + FlowLine.snapshotLimit
        #expect(FlowCheckCall(uri: "/flow?line=l&limit=999999999")?.limit == longest)
        #expect(FlowCheckCall(uri: "/flow?line=l")?.deadline == FlowLine.defaultTimeLimit + FlowCheckCall.margin)
        #expect(FlowCheckCall(uri: "/flow?line=&check=c") == nil)
        #expect(FlowCheckCall(uri: "/flow") == nil)
    }

    @Test func tokensMatchOnlyWhenEveryByteMatches() {
        #expect(HookGate.tokensMatch("abc", "abc"))
        #expect(!HookGate.tokensMatch("abc", "abd"))
        #expect(!HookGate.tokensMatch("abc", "abcd"))
        #expect(!HookGate.tokensMatch("", "abc"))
    }
}

@Suite("The connection slots of a hook server")
struct HookSlotsTests {
    private let limits = HookLimits(generalConnections: 2, toolCalls: 1, longRequests: 1, reportWaits: 1)

    @Test func aFullGeneralPoolAdmitsNoConnection() throws {
        let slots = HookSlots(limits: limits)
        let first = try #require(slots.admit())
        _ = try #require(slots.admit())
        #expect(slots.admit() == nil)
        #expect(slots.count(in: .general) == 2)
        first.release()
        #expect(slots.admit() != nil)
    }

    @Test func aSlotMovesToEachPoolAndAFullPoolRefuses() throws {
        for pool in [HookPool.tools, .long, .reportWaits] {
            let slots = HookSlots(limits: limits)
            let first = try #require(slots.admit())
            let second = try #require(slots.admit())
            #expect(first.move(to: pool))
            #expect(slots.count(in: pool) == 1)
            #expect(slots.count(in: .general) == 1)
            #expect(!second.move(to: pool))
            #expect(slots.count(in: .general) == 1)
            first.release()
            #expect(slots.count(in: pool) == 0)
            #expect(second.move(to: pool))
        }
    }

    @Test func aMoveToTheGeneralPoolKeepsTheSlot() throws {
        let slots = HookSlots(limits: limits)
        let slot = try #require(slots.admit())
        #expect(slot.move(to: .general))
        #expect(slots.count(in: .general) == 1)
    }

    @Test func releasingTwiceGivesBackOneSlot() throws {
        let slots = HookSlots(limits: limits)
        let first = try #require(slots.admit())
        let second = try #require(slots.admit())
        first.release()
        first.release()
        #expect(slots.count(in: .general) == 1)
        #expect(!first.move(to: .tools))
        second.release()
        #expect(slots.count(in: .general) == 0)
    }

    @Test func statusHooksAreAdmittedWhileTheToolsPoolIsFull() throws {
        let slots = HookSlots(limits: limits)
        let call = try #require(slots.admit())
        #expect(call.move(to: .tools))
        let hooks = try [#require(slots.admit()), #require(slots.admit())]
        #expect(hooks.allSatisfy { $0.move(to: .general) })
        #expect(slots.count(in: .tools) == 1)
        #expect(slots.count(in: .general) == 2)
    }

    @Test func theStandardLimitsAreTheTable() {
        let standard = HookLimits.standard
        #expect(HookPool.allCases.map(standard.size(of:)) == [64, 32, 16, 64])
        #expect(standard.headBytes == 16 * 1024)
        #expect(standard.headerFields == 64)
        #expect(standard.bodyBytes == 32 * 1024 * 1024)
        #expect(standard.requestTimeout == .seconds(10))
    }
}
