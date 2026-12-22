import DrakkarModel
import DrakkarProtocol

enum EngineCall {
    /// Decodes the params of such a call.
    ///
    /// - Parameters:
    ///   - type: The group's call.
    ///   - method: The method called.
    ///   - methods: The group's methods: another gets `methodNotFound`, as a host of another build would.
    ///   - name: The method of a call.
    ///   - message: The request.
    /// - Returns: The call.
    /// - Throws: `methodNotFound` for a method of no call, `invalidParams` for params that do not fit it.
    static func decode<Call: Codable & Sendable>(
        _ type: Call.Type,
        _ method: String,
        _ methods: [String],
        named name: (Call) -> String,
        from message: [UInt8]
    ) throws(RPCErrorObject) -> Call {
        guard methods.contains(method) else {
            throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
        }
        let call = try RPCCoding.decode(RPCRequest<Call>.self, from: message).params
        guard name(call) == method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        return call
    }
}
