#if DEBUG
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation

final class ScenarioTerminalViewer {
    nonisolated static let size = TerminalSize(cols: 49, rows: 24)

    private(set) var state: AgentTerminalState?
    private(set) var screen = ""
    private let client: HostClient
    private let agent: String
    private var input: OutboundStream?
    private var control: UInt32 = 0
    private var typed: UInt64 = 0
    private var following: [Task<Void, Never>] = []

    init(of engine: HostEngine, agent: String) async throws {
        self.agent = agent
        client = HostClient(
            identity: HostClient.Identity(
                build: AppBuild.build,
                client: ClientInfo(kind: .ios, id: "scenario-viewer", name: "Viewer"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory(as: .responder))
        following.append(
            Task { [weak self, client] in
                for await delivery in client.follow([.terminals], afterLag: .fromSnapshots) { self?.take(delivery) }
            }
        )
    }

    private func take(_ delivery: EventDelivery) {
        switch delivery {
        case .snapshot(_, let snapshots):
            let states = (try? snapshots.first?.payload.decode([AgentTerminalState].self)) ?? []
            state = states.first { $0.agentID == agent }
        case .event(let event):
            if case .terminalChanged(let changed) = event.body, changed.agentID == agent { state = changed }
        }
    }

    func requireControl(_ isTheirs: Bool) throws {
        try ScenarioCheckFailure.requireEqual(state?.controller != nil, isTheirs, "whether they control the terminal")
    }

    func open() async throws {
        guard let session = state?.sessionId else {
            throw ScenarioCheckFailure(expected: "the agent's terminal told", actual: "none")
        }
        try await takeControl()
        let streams = try await Self.attach(to: session, on: client)
        input = streams.outbound
        following.append(
            Task { [weak self] in
                do {
                    for try await chunk in streams.inbound { self?.show(chunk.bytes) }
                } catch {
                }
            }
        )
    }

    private nonisolated static func attach(
        to session: TerminalSessionID,
        on client: HostClient
    ) async throws -> TwoWayStream {
        try await client.open { stream in
            (
                RPCMethod.terminalAttach,
                TerminalAttachParams(sessionId: session, resume: nil, size: size, inputStream: stream)
            )
        }.streams
    }

    private func show(_ bytes: [UInt8]) {
        screen += String(bytes: bytes, encoding: .utf8) ?? ""
    }

    func takeControl() async throws {
        guard let session = state?.sessionId else { return }
        control = try await client.call(
            .terminalControlTake,
            TerminalControlTakeParams(sessionId: session, size: Self.size)
        ).control
    }

    func type(_ text: String) throws {
        let bytes = Array(text.utf8)
        try input?.type(bytes, at: typed, under: control)
        typed += UInt64(bytes.count)
    }

    func leave() async {
        following.forEach { $0.cancel() }
        await client.disconnect()
    }
}
#endif
