import DrakkarModel
import Foundation
import Network
import Synchronization

struct HookRequestHandler: Sendable {
    private static let log = DrakkarLog(.hooks)

    let gate: HookGate
    let receiver: any HookReceiver
    let unexpandedMCPHeaders: AsyncStream<AgentKind>.Continuation

    func check(_ head: HTTPHead) -> Result<HookAdmission, HookRefusal> {
        let result = gate.check(method: head.method, target: head.path, header: head.header)
        guard case .failure(let refusal) = result else { return result }
        if let message = refusal.logMessage {
            Self.log.error(message)
        }
        if refusal.reason == .unexpandedToken, refusal.route == .mcp {
            unexpandedMCPHeaders.yield(refusal.agent)
        }
        return result
    }
}

final class HookConnection: Sendable {
    private static let readSize = 64 * 1024

    private let connection: NWConnection
    private let handler: HookRequestHandler
    private let slot: HookSlot
    private let limits: HookLimits
    private let reader: Mutex<HTTPRequestReader>
    private let admission = Mutex<HookAdmission?>(nil)
    private let isReadWhole = Mutex(false)
    private let workEndingWithConnection = Mutex<Task<Void, Never>?>(nil)
    private let closed = Mutex(false)

    init(connection: NWConnection, handler: HookRequestHandler, slot: HookSlot, limits: HookLimits) {
        self.connection = connection
        self.handler = handler
        self.slot = slot
        self.limits = limits
        reader = Mutex(HTTPRequestReader(limits: limits))
    }

    func start(on queue: DispatchQueue) {
        let slot = self.slot
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting:
                self?.close()
            case .cancelled:
                slot.release()
                self?.workEndingWithConnection.withLock { $0 }?.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.dispatchInterval(limits.requestTimeout)) { [weak self] in
            guard let self, !self.isReadWhole.withLock({ $0 }) else { return }
            self.close()
        }
        receive(on: queue)
    }

    // Each cancel of an `NWConnection` writes lines of its own to the system log: only the first cancels.
    private func close() {
        let first = closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        if first { connection.cancel() }
    }

    private static func port(of endpoint: NWEndpoint?) -> UInt16? {
        guard case .hostPort(_, let port) = endpoint else { return nil }
        return port.rawValue
    }

    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
        let (seconds, attoseconds) = duration.components
        return .milliseconds(Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000))
    }

    private func receive(on queue: DispatchQueue) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                switch self.reader.withLock({ $0.append(data, check: self.refusal(of:)) }) {
                case .incomplete:
                    break
                case .complete(let request):
                    guard let admission = self.admission.withLock({ $0 }) else {
                        self.respond(HookStatus.badRequest.response)
                        return
                    }
                    self.answer(request, admission: admission, on: queue)
                    return
                case .failed(let status):
                    self.respond(status.response)
                    return
                }
            }
            if isComplete || error != nil {
                self.close()
            } else {
                self.receive(on: queue)
            }
        }
    }

    private func refusal(of head: HTTPHead) -> HookStatus? {
        switch handler.check(head) {
        case .failure(let refusal):
            return refusal.status
        case .success(let admitted):
            guard slot.move(to: admitted.pool) else { return .serviceUnavailable }
            admission.withLock { $0 = admitted }
            return nil
        }
    }

    private func answer(_ request: HTTPRequest, admission: HookAdmission, on queue: DispatchQueue) {
        isReadWhole.withLock { $0 = true }
        let hook = HookRequest(
            admission: admission,
            targetWithQuery: request.head.path,
            body: [UInt8](request.body),
            connection: HookConnectionPorts(
                caller: Self.port(of: connection.endpoint),
                server: Self.port(of: connection.currentPath?.localEndpoint)
            )
        )
        let wait = limits.wait(for: hook)
        let queuedInReadOrder = handler.receiver.queueHook(hook)
        let task = Task {
            let answer = await queuedInReadOrder.value(or: .empty)
            guard !self.closed.withLock({ $0 }) else {
                answer.settle?(false)
                return
            }
            self.respond(answer.response, settle: answer.settle)
        }
        queue.asyncAfter(deadline: .now() + Self.dispatchInterval(wait.limit)) { [weak self] in
            self?.close()
        }
        guard wait.endsWithConnection else { return }
        workEndingWithConnection.withLock { $0 = task }
        closeWhenCallerHangsUp()
    }

    private func closeWhenCallerHangsUp() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.readSize) { _, _, isComplete, error in
            if isComplete || error != nil {
                self.close()
            } else {
                self.closeWhenCallerHangsUp()
            }
        }
    }

    private func freeSlotWithoutWaitingForCancel() {
        slot.release()
    }

    private func respond(_ response: Data, settle: (@Sendable (_ sent: Bool) -> Void)? = nil) {
        freeSlotWithoutWaitingForCancel()
        connection.send(
            content: response,
            isComplete: true,
            completion: .contentProcessed { error in
                settle?(error == nil)
                self.close()
            }
        )
    }
}
