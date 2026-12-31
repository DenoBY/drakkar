import DrakkarModel
import DrakkarProtocol
import Foundation

/// Tells every connected machine that the user is at this Mac: its devices ring only once they left.
@MainActor
final class UserPresenceTelling {
    private struct Followed {
        let client: HostClient
        let task: Task<Void, Never>
        var told: ContinuousClock.Instant?
    }

    static let lookInterval: Duration = .seconds(15)
    /// With a look between, a host learns of a touch within a minute: half of what makes the user away.
    static let leastNews: Duration = .seconds(45)
    private static let log = DrakkarLog(.system)

    private var following: [HostID: Followed] = [:]
    var hosts: Set<HostID> { Set(following.keys) }
    private var looking: Task<Void, Never>?
    private let sinceLastInput: @MainActor () -> Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async throws -> Void

    init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        sinceLastInput: @escaping @MainActor () -> Duration
    ) {
        self.now = now
        self.sleep = sleep
        self.sinceLastInput = sinceLastInput
    }

    isolated deinit {
        stop()
    }

    func follow(_ clients: [HostID: HostClient]) {
        for (host, followed) in following where clients[host] !== followed.client {
            followed.task.cancel()
            following[host] = nil
        }
        for (host, client) in clients where following[host] == nil {
            let task = Task { [weak self] in
                for await _ in await client.connections() {
                    guard !Task.isCancelled else { return }
                    self?.following[host]?.told = nil
                    await self?.tell(host)
                }
            }
            following[host] = Followed(client: client, task: task)
        }
        guard !clients.isEmpty else {
            looking?.cancel()
            looking = nil
            return
        }
        look()
    }

    func stop() {
        following.values.forEach { $0.task.cancel() }
        following = [:]
        looking?.cancel()
        looking = nil
    }

    private func look() {
        guard looking == nil else { return }
        looking = Task { [weak self, sleep] in
            while (try? await sleep(Self.lookInterval)) != nil {
                guard let hosts = self?.following.keys else { return }
                // Not one after another: a server that does not answer would leave the others without the word.
                for host in hosts { Task { await self?.tell(host) } }
            }
        }
    }

    private func tell(_ host: HostID) async {
        guard let followed = following[host] else { return }
        let ago = sinceLastInput()
        let input = now() - ago
        if let told = followed.told, input - told < Self.leastNews { return }
        guard case .connected(let answer, .compatible) = await followed.client.state,
            answer.capabilities.contains(.push), following[host]?.client === followed.client
        else { return }
        following[host]?.told = input
        do throws(HostError) {
            _ = try await followed.client.call(.pushUserSeen, UserSeenParams(ago))
        } catch {
            Self.log.info("A host was not told that the user is there", error: error)
            following[host]?.told = nil
        }
    }
}
