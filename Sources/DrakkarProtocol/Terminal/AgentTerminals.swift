package struct AgentTerminalState: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    package var agentID: String
    package var controller: TerminalController?
    package var control: UInt32
    package var size: TerminalSize?

    package init(
        sessionId: TerminalSessionID,
        agentID: String,
        controller: TerminalController? = nil,
        control: UInt32,
        size: TerminalSize? = nil
    ) {
        self.sessionId = sessionId
        self.agentID = agentID
        self.controller = controller
        self.control = control
        self.size = size
    }
}

package struct TerminalController: Codable, Hashable, Sendable {
    package var device: DeviceKind?

    package init(device: DeviceKind? = nil) {
        self.device = device
    }
}

package struct TerminalControlTakeParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    package var size: TerminalSize

    package init(sessionId: TerminalSessionID, size: TerminalSize) {
        self.sessionId = sessionId
        self.size = size
    }
}

package struct TakenTerminalControl: Codable, Hashable, Sendable {
    package var control: UInt32

    package init(control: UInt32) {
        self.control = control
    }
}

package struct TerminalSnapshotParams: Codable, Hashable, Sendable {
    package var sessionId: TerminalSessionID
    package var streamId: UInt32

    package init(sessionId: TerminalSessionID, streamId: UInt32) {
        self.sessionId = sessionId
        self.streamId = streamId
    }
}

extension RPCMethod where Params == TerminalControlTakeParams, Result == TakenTerminalControl {
    package static var terminalControlTake: Self { Self("terminal.control.take", changesState: false) }
}

extension RPCMethod where Params == TerminalSnapshotParams, Result == Empty {
    package static var terminalSnapshot: Self { Self("terminal.snapshot", changesState: false) }
}

extension HostError.RefusalReason {
    package static let notInControl = HostError.RefusalReason(rawValue: "notInControl")
}
