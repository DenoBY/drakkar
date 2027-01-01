import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct TerminalControlWireTests {
    private let session = TerminalSessionID(rawValue: "t-1")
    private let size = TerminalSize(cols: 49, rows: 40)

    private func json(_ value: some Encodable & Sendable) throws -> String {
        let encoder = RPCCoding.encoder
        encoder.outputFormatting.insert(.sortedKeys)
        return try #require(String(bytes: encoder.encode(value), encoding: .utf8))
    }

    private func read<Value: Decodable>(_ json: String, as type: Value.Type = Value.self) throws -> Value {
        try RPCCoding.decode(type, from: Array(json.utf8))
    }

    private func check<Params, Result>(
        _ method: RPCMethod<Params, Result>,
        _ name: String,
        _ params: (value: Params, json: String),
        _ result: (value: Result, json: String)
    ) throws where Params: Equatable, Result: Equatable {
        #expect(method.name == name)
        #expect(try json(params.value) == params.json)
        #expect(try read(params.json) == params.value)
        #expect(try json(result.value) == result.json)
        #expect(try read(result.json) == result.value)
    }

    @Test func callsAreExactlyThese() throws {
        try check(
            .terminalControlTake,
            "terminal.control.take",
            (
                TerminalControlTakeParams(sessionId: session, size: size),
                #"{"sessionId":"t-1","size":{"cols":49,"rows":40}}"#
            ),
            (TakenTerminalControl(control: 7), #"{"control":7}"#)
        )
        try check(
            .terminalSnapshot,
            "terminal.snapshot",
            (TerminalSnapshotParams(sessionId: session, streamId: 3), #"{"sessionId":"t-1","streamId":3}"#),
            (Empty(), "{}")
        )
        #expect(try json(HostError.RefusalReason.notInControl) == #""notInControl""#)
    }

    @Test(
        arguments: [
            (nil, #"{"inputStream":3,"sessionId":"t-1","size":{"cols":49,"rows":40}}"#),
            (9, #"{"historyRows":9,"inputStream":3,"sessionId":"t-1","size":{"cols":49,"rows":40}}"#),
        ] as [(Int?, String)]
    )
    func attachNamesTheRowsOfTheHistoryOnlyWhenItWantsSome(rows: Int?, wire: String) throws {
        let params = TerminalAttachParams(
            sessionId: session,
            resume: nil,
            size: size,
            inputStream: 3,
            historyRows: rows
        )
        #expect(try json(params) == wire)
        #expect(try read(wire) == params)
    }

    @Test(
        arguments: [
            (nil, #"{"sessionId":"t-1","size":{"cols":49,"rows":40}}"#),
            (7, #"{"control":7,"sessionId":"t-1","size":{"cols":49,"rows":40}}"#),
        ] as [(UInt32?, String)]
    )
    func resizeNamesTheControlOnlyWhenItHasOne(control: UInt32?, wire: String) throws {
        let params = TerminalResizeParams(sessionId: session, size: size, control: control)
        #expect(try json(params) == wire)
        #expect(try read(wire) == params)
    }

    @Test func stateOfANewerHostReads() throws {
        let wire =
            #"{"agentID":"pane-1","control":7,"controller":{"device":"Watch","name":"n"},"sessionId":"t-1","isLocked":true}"#
        let state = try read(wire, as: AgentTerminalState.self)
        #expect(state.controller == TerminalController(device: DeviceKind(rawValue: "Watch")))
        #expect(state.size == nil)
    }

    @Test func hostSaysThatItsTerminalsAreControlled() throws {
        #expect(Capability.ofHost.contains(.terminalControl))
        #expect(try json(Capability.terminalControl) == #""terminalControl""#)
    }

    @Test func recordNamesItsTerminalOnlyWhenItHasOne() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var record = AgentRecord(agentID: "pane-1", sessionID: "s-1", status: .done, usage: nil, at: at)
        let older = try JSONValue(encoding: record)
        #expect(older["terminal"] == nil)
        #expect(try older.decode(AgentRecord.self) == record)
        record.terminal = session
        let newer = try JSONValue(encoding: record)
        #expect(newer["terminal"] == "t-1")
        #expect(try newer.decode(AgentRecord.self) == record)
    }
}
