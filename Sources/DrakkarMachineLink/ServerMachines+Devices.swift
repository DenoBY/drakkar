import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import DrakkarState
import Foundation

extension ServerMachines: ServerOwners {
    static let devicesLimit: Duration = .seconds(30)

    package func trust(_ owner: String, on name: String) async throws(ServerOwnerFailure) -> ServerDeviceKeys {
        guard !withdrawingDevices.contains(name) else {
            throw ServerOwnerFailure(sentence: "The server is being removed.")
        }
        devicesOwners[name] = owner
        let run = try await runDevices(owner, forgetting: false, on: name)
        for line in run.output.split(whereSeparator: \.isNewline).reversed() {
            if let keys = try? JSONDecoder().decode(ServerDeviceKeys.self, from: Data(line.utf8)) { return keys }
        }
        throw ServerOwnerFailure(sentence: "The server did not tell its keys.")
    }

    package func forget(_ owner: String, on name: String) async throws(ServerOwnerFailure) {
        _ = try await runDevices(owner, forgetting: true, on: name)
    }

    /// The host may stay there: with the devices known it would hold its agents' asks for them.
    func withdrawDevices(from name: String) async {
        guard let owner = devicesOwners.removeValue(forKey: name) else { return }
        withdrawingDevices.insert(name)
        do throws(ServerOwnerFailure) {
            try await forget(owner, on: name)
        } catch {
            Self.log.error("Remove: a server still trusts this Mac's devices", error: error, context: name)
        }
    }

    private func runDevices(
        _ owner: String,
        forgetting: Bool,
        on name: String
    ) async throws(ServerOwnerFailure) -> RemoteRun {
        guard let session = sessions[name] else { throw ServerOwnerFailure(sentence: "The server is gone.") }
        let run: RemoteRun
        do {
            let command = try RemoteCommand.hostDevices(build: kit.build, owner: owner, forgetting: forgetting)
            run = try await session.run(command, input: [], limit: Self.devicesLimit)
        } catch {
            throw ServerOwnerFailure(sentence: ErrorText.of(error))
        }
        guard run.status == 0 else { throw ServerOwnerFailure(sentence: run.errors) }
        return run
    }
}
