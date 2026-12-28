import DrakkarLink
import DrakkarModel
import DrakkarProtocol

extension DeviceRegistry {
    struct Caller {
        let id: RequestID
        let window: String
        let connection: FrameConnection
    }

    private enum Later: Sendable {
        case makeCode(Int)
        case unlock
        case prove(DeviceWindowClaim)
    }

    func answer(
        _ method: String,
        _ message: [UInt8],
        for caller: Caller,
        on engine: isolated some DevicesEngine
    ) {
        do throws(RPCErrorObject) {
            let call = try EngineCall.decode(
                DeviceCall.self,
                method,
                DeviceCall.methods,
                named: \.method,
                from: message
            )
            do throws(HostError) {
                try answer(call, for: caller, on: engine)
            } catch {
                throw RPCErrorObject(error)
            }
        } catch {
            engine.send(RPCFailure(id: caller.id, error: error), on: caller.connection)
        }
    }

    private func answer(
        _ call: DeviceCall,
        for caller: Caller,
        on engine: isolated some DevicesEngine
    ) throws(HostError) {
        switch call {
        case .list: break
        case .begin:
            return later(.makeCode(startCode(for: caller.window, on: engine)), for: caller, on: engine)
        case .connect(let request): try connect(request, on: engine)
        case .cancel: cancelCode(on: engine)
        case .remove(let device): try remove(HostEngine.DeviceID(rawValue: device), on: engine)
        case .unlock: return later(.unlock, for: caller, on: engine)
        case .setServers(let servers): try setServers(servers, on: engine)
        case .trust(let server):
            return engine.reply(caller.id, try trust(of: server), on: caller.connection)
        case .serverKeeps(let server, let devices): serverKeeps(server, devices, on: engine)
        case .proveWindow(let claim): return later(.prove(claim), for: caller, on: engine)
        }
        engine.reply(caller.id, state(on: engine), on: caller.connection)
    }

    private func later(_ work: Later, for caller: Caller, on engine: isolated some DevicesEngine) {
        engine.background.run { [weak engine] in
            await engine?.isolated { await $0.devices?.finish(work, for: caller, on: $0) }
        }
    }

    private func finish(_ work: Later, for caller: Caller, on engine: isolated some DevicesEngine) async {
        do throws(HostError) {
            switch work {
            case .makeCode(let turn):
                engine.reply(
                    caller.id,
                    try await makeCode(turn, on: engine),
                    on: caller.connection
                )
            case .unlock:
                await readKeys(mayAsk: true, on: engine)
                engine.reply(caller.id, state(on: engine), on: caller.connection)
            case .prove(let claim):
                engine.reply(caller.id, try await prove(claim, on: engine), on: caller.connection)
            }
        } catch {
            engine.send(RPCFailure(id: caller.id, error: RPCErrorObject(error)), on: caller.connection)
        }
    }

    private func prove(
        _ claim: DeviceWindowClaim,
        on engine: isolated some DevicesEngine
    ) async throws(HostError) -> DeviceSignature {
        await readKeys(mayAsk: false, on: engine)
        guard let owner = keys?.owner, let challenge = Challenge(hex: claim.challenge) else {
            throw .refused(.noDeviceKeys)
        }
        let proof = WindowProof(
            hostId: claim.hostId.rawValue,
            run: claim.run,
            connection: claim.connection,
            challenge: challenge
        )
        guard let signature = try? proof.signature(by: owner, cryptography: cryptography) else { throw .internal }
        return DeviceSignature(signature: signature.hex)
    }
}
