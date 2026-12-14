import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct JSONRPCTests {
    @Test func requestRoundTripsWithItsKey() throws {
        let key = UUID()
        let request = RPCRequest(
            id: RequestID(rawValue: 42),
            method: "git.commit",
            params: CancelParams(id: RequestID(rawValue: 7)),
            requestKey: key
        )
        let json = try RPCCoding.encode(request)
        #expect(try RPCEnvelope(json: json) == .request(id: RequestID(rawValue: 42), method: "git.commit"))
        let decoded = try RPCCoding.decode(RPCRequest<CancelParams>.self, from: json)
        #expect(decoded.params == CancelParams(id: RequestID(rawValue: 7)))
        #expect(decoded.requestKey == key)
    }

    @Test func readingRequestHasNoKey() throws {
        let json = try RPCCoding.encode(RPCRequest(id: RequestID(rawValue: 1), method: "git.status", params: Empty()))
        #expect(!(String(bytes: json, encoding: .utf8) ?? "").contains("requestKey"))
        #expect((String(bytes: json, encoding: .utf8) ?? "").contains(#""params":{}"#))
    }

    @Test func envelopeTellsMessagesApart() throws {
        let cases: [(String, RPCEnvelope)] = [
            (
                #"{"jsonrpc":"2.0","id":3,"method":"a.b","params":{}}"#,
                .request(id: RequestID(rawValue: 3), method: "a.b")
            ),
            (#"{"jsonrpc":"2.0","method":"event","params":{}}"#, .notification(method: "event")),
            (#"{"jsonrpc":"2.0","id":3,"result":{"x":1}}"#, .success(id: RequestID(rawValue: 3))),
            (#"{"jsonrpc":"2.0","id":3,"result":null}"#, .success(id: RequestID(rawValue: 3))),
            (
                #"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}"#,
                .failure(id: nil, error: RPCErrorObject(code: -32700, message: "parse error"))
            ),
        ]
        for (json, envelope) in cases {
            #expect(try RPCEnvelope(json: Array(json.utf8)) == envelope, "\(json)")
        }
    }

    @Test func brokenJSONIsAParseError() {
        #expect(code { _ = try RPCEnvelope(json: Array(#"{"jsonrpc":"2.0","#.utf8)) } == RPCErrorObject.parseError)
        #expect(code { _ = try RPCEnvelope(json: [0xFF, 0xFE]) } == RPCErrorObject.parseError)
    }

    @Test(arguments: [
        #"[{"jsonrpc":"2.0","method":"a.b"}]"#,
        #"{"method":"a.b","id":1}"#,
        #"{"jsonrpc":"1.0","method":"a.b","id":1}"#,
        #"{"jsonrpc":"2.0","method":"a.b","id":"1"}"#,
        #"{"jsonrpc":"2.0","method":"a.b","id":null}"#,
        #"{"jsonrpc":"2.0","id":1}"#,
        #"{"jsonrpc":"2.0","id":1,"result":{},"error":{"code":1,"message":""}}"#,
        #"{"jsonrpc":"2.0","method":"a.b","result":{}}"#,
    ])
    func notJSONRPCIsAnInvalidRequest(json: String) {
        #expect(code { _ = try RPCEnvelope(json: Array(json.utf8)) } == RPCErrorObject.invalidRequest)
    }

    @Test func paramsOfAnotherShapeAreInvalidParams() {
        let json = Array(#"{"jsonrpc":"2.0","id":1,"method":"$/cancel","params":{"id":"x"}}"#.utf8)
        #expect(
            code { _ = try RPCCoding.decode(RPCRequest<CancelParams>.self, from: json) } == RPCErrorObject.invalidParams
        )
    }

    @Test func unknownFieldsAreIgnored() throws {
        let json = Array(
            #"{"jsonrpc":"2.0","id":1,"future":true,"method":"$/cancel","params":{"id":2,"why":"user"}}"#.utf8
        )
        #expect(try RPCCoding.decode(RPCRequest<CancelParams>.self, from: json).params.id == RequestID(rawValue: 2))
    }

    @Test func oversizedMessageIsNotEncoded() {
        let notification = RPCNotification(method: "x", params: String(repeating: "a", count: Frame.maximumRPCBytes))
        #expect(throws: HostError.internal) { try RPCCoding.encode(notification) }
    }

    static let hostErrors: [HostError] = [
        .notFound, .conflict, .busy(.agentRunning), .busy(.setupRunning), .needsApproval,
        .refused(.init(rawValue: "liveAgents")), .offline, .versionMismatch, .unauthorized, .cancelled,
        .internal, .outcomeUnknown, .files(.alreadyExists("a.txt")),
        .rollback(.missingBase(path: "a.txt", revision: "HEAD")),
        .automation(.noSuchFolder(slug: "morning-logs")),
        .automation(.writeFailed(path: "inbox/a.json", reason: "No space left on device")),
        .sessions(.readFailed(path: "s.jsonl", reason: "Permission denied")), .sessions(.emptyTitle),
        .worktree(.nameTaken("ws-1")),
        .worktree(.git(.commandFailed(command: "worktree add", status: 128, message: "m"))),
        .agentFiles(.elsewhere(base: "/repo")), .agentFiles(.busy),
        .automationMove(.exists(slug: "morning-logs")), .automationMove(.running),
        .automationMove(.invalidPackage("data/../x isn't a path inside the folder.")),
        .agentSetup(.claude, .notInstalled), .agentSetup(.claude, .claudeFailed("Error: not signed in")),
    ]

    @Test(arguments: hostErrors)
    func hostErrorTravelsInData(error: HostError) throws {
        let failure = RPCFailure(id: RequestID(rawValue: 5), error: RPCErrorObject(error))
        let json = try RPCCoding.encode(failure)
        guard case .failure(let id, let object) = try RPCEnvelope(json: json) else {
            Issue.record("not a failure")
            return
        }
        #expect(id == RequestID(rawValue: 5))
        #expect(object.hostError == error)
        #expect((-32099 ... -32000).contains(object.code))
    }

    @Test func hostErrorCodesAreDistinct() {
        let codes = Self.hostErrors.map(\.code)
        #expect(Set(codes).count == Set(Self.hostErrors.map(\.kind)).count)
    }

    @Test func busyCarriesItsReason() throws {
        let json = try RPCCoding.encode(RPCErrorObject(.busy(.setupRunning)))
        let data = try #require(try RPCCoding.decode([String: JSONValue].self, from: json)["data"])
        #expect(data == .object(["kind": .string("busy"), "reason": .string("setupRunning")]))
    }

    @Test func agentSetupFailureNamesItsAgent() throws {
        let json = try RPCCoding.encode(RPCErrorObject(.agentSetup(.claude, .unknownVersion("9.9.9"))))
        let data = try #require(try RPCCoding.decode([String: JSONValue].self, from: json)["data"])
        #expect(
            data
                == .object([
                    "kind": .string("agentSetup"), "agent": .string("claude"),
                    "agentSetup": .object(["unknownVersion": .object(["_0": .string("9.9.9")])]),
                ])
        )
    }

    @Test func claudeKindIsClaudesAgentSetup() throws {
        let json = Array(
            #"{"jsonrpc":"2.0","id":1,"error":{"code":-32018,"message":"claude","data":{"kind":"claude","claude":{"notInstalled":{}}}}}"#
                .utf8
        )
        guard case .failure(_, let error) = try RPCEnvelope(json: json) else {
            Issue.record("not a failure")
            return
        }
        #expect(error.hostError == .agentSetup(.claude, .notInstalled))
    }

    @Test func errorOfANewerHostIsInternal() throws {
        let json = Array(
            #"{"jsonrpc":"2.0","id":1,"error":{"code":-32050,"message":"x","data":{"kind":"quota"}}}"#.utf8
        )
        guard case .failure(_, let error) = try RPCEnvelope(json: json) else {
            Issue.record("not a failure")
            return
        }
        #expect(error.data == nil)
        #expect(error.hostError == .internal)
    }

    @Test func unknownMethodMeansTheBuildsDiffer() {
        #expect(RPCErrorObject(code: RPCErrorObject.methodNotFound, message: "").hostError == .versionMismatch)
        #expect(RPCErrorObject(code: RPCErrorObject.invalidParams, message: "").hostError == .internal)
    }

    @Test func failureWithUnknownIDSendsNull() throws {
        let json = try RPCCoding.encode(
            RPCFailure(id: nil, error: RPCErrorObject(code: -32700, message: "parse error"))
        )
        #expect((String(bytes: json, encoding: .utf8) ?? "").contains(#""id":null"#))
    }

    @Test func methodGroupIsTheNamePrefix() {
        #expect(RPCMethod<InitializeParams, InitializeResult>.initialize.group == "host")
        #expect(RPCMethod<EventsSubscribeParams, EventsSubscribeResult>.eventsSubscribe.group == "events")
    }

    private func code(of body: () throws -> Void) -> Int? {
        do {
            try body()
            return nil
        } catch {
            return (error as? RPCErrorObject)?.code
        }
    }
}
