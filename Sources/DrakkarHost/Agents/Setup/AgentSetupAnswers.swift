import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The `agentSetup.*` calls of an agent a server's host installs, sets up and signs in for its agents.
struct AgentSetupAnswers: AgentSetupCalls {
    let setup: any AgentSetupParts
    let watches: Watches

    func answer(_ request: AgentSetupCall) async throws -> CallReply {
        do throws(AgentSetupFailure) {
            return try await answering(request)
        } catch {
            throw HostError.agentSetup(setup.kind, error)
        }
    }

    private func answering(_ request: AgentSetupCall) async throws(AgentSetupFailure) -> CallReply {
        switch request {
        case .status:
            return .value(AgentSetupStatus(installed: setup.installer.installed()))
        case .install(let version, let id):
            let lines = await setup.installer.install(version)
            return await live(id) { stream in await Self.forward(lines, to: stream) }
        case .instructionsList:
            return .value(AgentInstructionsList(files: await setup.instructions.listed()))
        case .instructionsSync(let files):
            return .value(try await setup.instructions.sync(files))
        case .settingsSync(let settings):
            return .value(try await setup.syncSettings(settings))
        case .authStatus:
            return .value(try await setup.signIn.status())
        case .authLogin(let id):
            let lines = await setup.signIn.login(id)
            return await live(id) { stream in await Self.forward(lines, to: stream) }
        case .proxySet(let proxy):
            try setup.agentProxy.keep(proxy)
            return .value(Empty())
        case .proxyCheck:
            return .value(await setup.agentProxy.check(setup.proxyProbe, by: setup.processes))
        case .authSubmitCode, .authSetToken, .authLogout, .stop:
            try await act(request)
            return .value(Empty())
        }
    }

    /// Does what a call that answers nothing asks.
    private func act(_ request: AgentSetupCall) async throws(AgentSetupFailure) {
        switch request {
        case .authSubmitCode(let id, let code): try await setup.signIn.submit(code, to: id)
        case .authSetToken(let kind, let value): try await setup.signIn.setToken(kind, value)
        case .authLogout: try await setup.signIn.logout()
        case .stop(let id): await watches.stop(id)
        default: break
        }
    }

    /// A live stream that `work` writes until `agentSetup.stop` with `id` or the end of the connection.
    private func live(_ id: UUID, _ work: @escaping @Sendable (LiveStream) async -> Void) async -> CallReply {
        await watches.expect(id)
        let watches = watches
        return .live { stream in
            let task = Task { await work(stream) }
            guard await watches.add(id, task) else {
                task.cancel()
                await task.value
                return
            }
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            await watches.remove(id, task)
        }
    }

    /// Sends every line of `lines`, a JSON value a line, then ends the stream.
    private static func forward<Line: Encodable & Sendable>(_ lines: AsyncStream<Line>, to stream: LiveStream) async {
        let encoder = RPCCoding.encoder
        for await line in lines {
            guard let encoded = try? encoder.encode(line) else { break }
            do {
                try await stream.write(Array(encoded) + [UInt8(ascii: "\n")])
            } catch {
                break
            }
        }
        stream.finish()
    }
}
