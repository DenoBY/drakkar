import DrakkarModel
import DrakkarProtocol
import Foundation

/// Tells every connected machine that the user is at this Mac: its devices ring only once they left.
@MainActor
final class UserPresenceTelling {
    static let lookInterval: Duration = .seconds(15)
    /// With a look between, a host learns of a touch within a minute: half of what makes the user away.
    static let leastNews: Duration = .seconds(45)
    private static let log = DrakkarLog(.system)

    private let following = HostFollowings()
    private var told: [HostID: ContinuousClock.Instant] = [:]
    var hosts: Set<HostID> { following.hosts }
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
        following.follow(clients) { host in
            told[host] = nil
        } start: { host, client in
            Task { [weak self] in
                for await _ in await client.connections() {
                    guard !Task.isCancelled else { return }
                    self?.told[host] = nil
                    await self?.tell(host)
                }
            }
        }
        guard !clients.isEmpty else {
            looking?.cancel()
            looking = nil
            return
        }
        look()
    }

    func stop() {
        following.stop()
        told = [:]
        looking?.cancel()
        looking = nil
    }

    private func look() {
        guard looking == nil else { return }
        looking = Task { [weak self, sleep] in
            while (try? await sleep(Self.lookInterval)) != nil {
                guard let hosts = self?.following.hosts else { return }
                // Not one after another: a server that does not answer would leave the others without the word.
                for host in hosts { Task { await self?.tell(host) } }
            }
        }
    }

    private func tell(_ host: HostID) async {
        guard let client = following.client(of: host) else { return }
        let ago = sinceLastInput()
        let input = now() - ago
        if let told = told[host], input - told < Self.leastNews { return }
        guard case .connected(let answer, .compatible) = await client.state,
            answer.capabilities.contains(.push), following.client(of: host) === client
        else { return }
        told[host] = input
        do throws(HostError) {
            _ = try await client.call(.pushUserSeen, UserSeenParams(ago))
        } catch {
            Self.log.info("A host was not told that the user is there", error: error)
            told[host] = nil
        }
    }
}
