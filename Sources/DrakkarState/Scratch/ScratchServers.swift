import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

struct AnsweringServer {
    var host: HostID
    var client: HostClient
    var folder: URL
    /// Its sessions, as a place of the server reads them there.
    var sessions: any SessionStore
}

@MainActor
final class ScratchServers {
    weak var app: (any ScratchApp)?
    /// How long a start on a server waits for it to answer, as at a launch, before it says it is not connected.
    var wait = Duration.seconds(15)
    private let services: StoreServices

    /// The Scratch folder of a server under its home, for a host that does not tell it.
    private static let folder = ".drakkar-host/scratch"

    init(services: StoreServices) {
        self.services = services
    }

    enum Reach {
        /// It is not in the machine list any more.
        case gone
        case silent
        case answers(AnsweringServer)
    }

    /// The server `host` once it answers, waiting for it as at a launch, when it may not have connected yet.
    func reach(_ host: HostID) async -> Reach {
        await app?.machines.serversLoaded()
        let clock = ContinuousClock()
        let deadline = clock.now + wait
        while true {
            // Re-check after await: the list and what answers change meanwhile.
            guard let machines = app?.machines, machines.serverName(of: host) != nil else { return .gone }
            if let answering = answering(host) { return .answers(answering) }
            guard clock.now < deadline else { return .silent }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    func sessions(of machine: HostID?) -> (any SessionStore)? {
        guard let machine else { return services.sessions }
        return answering(machine)?.sessions
    }

    private func answering(_ host: HostID) -> AnsweringServer? {
        guard let machines = app?.machines, let name = machines.serverName(of: host),
            let reach = machines.reached[name], reach.hostId == host, let client = machines.link(of: name)?.client
        else { return nil }
        let scratch = reach.scratch ?? reach.home.appending(path: Self.folder, directoryHint: .isDirectory)
        // The same sessions a place of the server reads there.
        let sessions =
            services.serverParts?(ServerPlace(client: client, home: reach.home, name: name)).sessions
            ?? HostSessionStore(client: client)
        return AnsweringServer(host: host, client: client, folder: scratch, sessions: sessions)
    }
}
