import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol HookReadingEngine: AreaEngine {
    func takeHook(_ input: HostAgents.Input, of request: HookRequest, receivedAt: Date) -> HookReceipt
    func startContext(of receipt: HookReceipt, _ request: HookRequest) async -> [UInt8]?
    func flowCheckTarget(ofAgent agentID: String?, _ call: FlowCheckCall) async -> FlowCheckTarget?
}

extension HostEngine: HookReadingEngine {
    func takeHook(_ input: HostAgents.Input, of request: HookRequest, receivedAt: Date) -> HookReceipt {
        turns.read(input, of: request, receivedAt: receivedAt, on: self)
    }

    func startContext(of receipt: HookReceipt, _ request: HookRequest) async -> [UInt8]? {
        await work.startContext(of: receipt, request, on: self)
    }
}
