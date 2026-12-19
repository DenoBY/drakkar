import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// `events.subscribe` and the `git` topic: what every host's journal does the same.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func gitTopicTellsOfAChangeTheHostRan(kind: HostKind) async throws {
        // A host of its own: the journal of a shared one tells of other tests' changes too.
        try await kind.withFreshHost { host, _ in
            let client = client(of: host)
            try await client.connect(over: try await host.connect())
            let git = HostGitClient(client: client)
            let fixture = try await repository(with: git, on: host)
            var deliveries = await client.events([.git]).makeAsyncIterator()
            // A client with nothing yet starts from the topics' snapshot.
            guard case .snapshot(let position, let snapshots) = try await deliveries.next() else {
                Issue.record("No snapshot first")
                return
            }
            #expect(position.hostId == host.identity.hostId)
            #expect(snapshots.map(\.topic) == [.git])
            try await fixture.write("b.txt", "b\n")
            try await git.add(paths: ["b.txt"], in: fixture.repository)
            guard case .event(let event) = try await deliveries.next() else {
                Issue.record("No event of the change")
                return
            }
            #expect(event.topic == .git)
            #expect(event.body == .changed(.git, kind: "git.add", origin: nil))
            // The host tells the run its `seq` counts in, the one the handshake named.
            #expect(event.runId == position.runId)
            #expect(event.key == fixture.repository.path(percentEncoded: false))
            // A change git refused may still have moved the repository: it is told too.
            await #expect(throws: GitError.self) {
                try await git.checkout("no-such-branch", track: false, in: fixture.repository)
            }
            guard case .event(let refused) = try await deliveries.next() else {
                Issue.record("No event of the refused change")
                return
            }
            #expect(refused.body == .changed(.git, kind: "git.checkout", origin: nil))
        }
    }

    @Test(arguments: HostKind.allCases)
    func subscriberComingBackGetsWhatItMissed(kind: HostKind) async throws {
        // A host of its own: the journal of a shared one tells of other tests' changes too.
        try await kind.withFreshHost { host, _ in
            let first = client(of: host)
            try await first.connect(over: try await host.connect())
            let git = HostGitClient(client: first)
            let fixture = try await repository(with: git, on: host)
            var deliveries = await first.events([.git]).makeAsyncIterator()
            let start = try #require(try await deliveries.next())
            try await fixture.write("c.txt", "c\n")
            try await git.add(paths: ["c.txt"], in: fixture.repository)
            let second = client(of: host)
            try await second.connect(over: try await host.connect())
            var resumed = await second.events([.git], after: start.position).makeAsyncIterator()
            guard case .event(let event) = try await resumed.next() else {
                Issue.record("The missed event did not come")
                return
            }
            #expect(event.body == .changed(.git, kind: "git.add", origin: nil))
        }
    }
}
