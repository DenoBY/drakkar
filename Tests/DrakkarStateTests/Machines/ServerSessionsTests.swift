import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

private let devSession = "3c5d1f0a-9e27-4b68-8a41-6f2d0c7b9e13"

/// Sessions of every machine of a project: each place's sessions in one list, each going on in its place on its
/// machine, a server that does not answer listing what it last told, kept for the next launch.
@MainActor
@Suite(.hangGuard)
struct ServerSessionsTests {
    private func summary(_ id: String, title: String, in folder: URL, updated: TimeInterval) -> SessionSummary {
        SessionSummary(
            id: id,
            agent: .claude,
            cwd: folder,
            title: title,
            titleSource: .generated,
            branch: "main",
            messageCount: 4,
            startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: updated),
            isHeadless: false,
            transcript: URL(filePath: "/t/\(id).jsonl")
        )
    }

    private struct Fixture {
        let harness: Harness
        let server: PlaceStoresTests.Server
        let project: ProjectStore
        let place: ProjectStore
        let sessions: SessionsStore
    }

    /// A project with a place on a server, each with a session, and the Sessions list of the project's tab following.
    private func fixture() async throws -> Fixture {
        let server = PlaceStoresTests.Server(workspaces: ["ring-buffer"])
        let harness = Harness(servers: server.parts)
        harness.sessions.summaries.withLock {
            $0 = [summary("s-mac", title: "Fix reattach after ssh drop", in: harness.root, updated: 100)]
        }
        server.sessions.summaries.withLock {
            $0 = [summary(devSession, title: "Ring buffer for pane scrollback", in: server.root, updated: 200)]
        }
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        let place = try #require(project.places.stores.first)
        #expect(await eventually { place.workspaceLayout != nil })
        let sessions = SessionsStore(project: project)
        sessions.resume()
        #expect(await eventually { Set(sessions.summaries.map(\.id)) == ["s-mac", devSession] })
        return Fixture(harness: harness, server: server, project: project, place: place, sessions: sessions)
    }

    @Test("The list holds every machine's sessions, newest first, each with its place there")
    func everyMachinesSessions() async throws {
        let fixture = try await fixture()
        let sessions = fixture.sessions
        #expect(sessions.summaries.map(\.id) == [devSession, "s-mac"])
        #expect(sessions.store(ofSession: devSession) === fixture.place)
        #expect(sessions.store(ofSession: "s-mac") === fixture.project)
        #expect(fixture.place.places.listedSessions?.map(\.id) == [devSession])
        #expect(fixture.project.places.listedSessions == nil)
        // Listed from the server: no more on their way.
        #expect(fixture.place.places.sessionsListed)
        let rows = sessions.untimedRows()
        #expect(rows.first { $0.id == devSession }?.place == .main)
        #expect(rows.first { $0.id == "s-mac" }?.place == .main)
        #expect(!sessions.isOffline(devSession))
    }

    @Test("Continue takes a server's session up in a new tab of its place there, which the project's tab shows")
    func continueOnItsMachine() async throws {
        let fixture = try await fixture()
        let row = try #require(fixture.sessions.untimedRows().first { $0.id == devSession })
        let tabs = fixture.place.tabs.count

        await fixture.sessions.continueSession(row)

        #expect(fixture.project.shownStore === fixture.place)
        #expect(fixture.place.tabs.count == tabs + 1)
        let pane = try #require(fixture.place.tabs.last?.agentPane)
        #expect(pane.sessionID == devSession)
        #expect(fixture.place.viewState.mode == .workspaces)
        #expect(fixture.project.tabs.allSatisfy { $0.agentPane?.sessionID != devSession })
    }

    @Test("A server that stops answering lists what it last told, refuses Continue and View, and its cache keeps them")
    func silentServerListsWhatItTold() async throws {
        let fixture = try await fixture()
        let sessions = fixture.sessions
        let tabs = fixture.place.tabs.count

        fixture.harness.store.machines.noteUnreached(fixture.server.name)

        #expect(sessions.isOffline(devSession))
        // What it lists once it answers again comes anew.
        #expect(!fixture.place.places.sessionsListed)
        #expect(Set(sessions.summaries.map(\.id)) == ["s-mac", devSession])
        let row = try #require(sessions.untimedRows().first { $0.id == devSession })
        await sessions.continueSession(row)
        await sessions.fork(row)
        sessions.view(row.summary)
        #expect(fixture.place.tabs.count == tabs)
        #expect(sessions.viewer == nil)
        // What the window kept of the place lists the session for the next launch while the server does not answer.
        let host = try #require(fixture.place.services.server?.id)
        #expect(
            await eventually {
                await fixture.server.cache.load(host)?.places.first?.sessions?.map(\.id) == [devSession]
            }
        )
    }

    @Test("A Mac that lists no sessions while a server answers keeps the stars of the Mac's sessions")
    func emptyPlaceListKeepsStars() async throws {
        let fixture = try await fixture()
        let sessions = fixture.sessions
        sessions.toggleFavourite("s-mac")
        sessions.toggleFavourite(devSession)

        fixture.harness.sessions.publish([])
        #expect(await eventually { sessions.summaries.map(\.id) == [devSession] })
        #expect(sessions.favourites == ["s-mac", devSession])
    }

    @Test("A session gone from its machine's list loses its star, unless another machine lists it")
    func goneSessionLosesStar() async throws {
        let fixture = try await fixture()
        let sessions = fixture.sessions
        let moved = summary("s-moved", title: "Move the session", in: fixture.harness.root, updated: 150)
        let mac = try #require(sessions.summaries.first { $0.id == "s-mac" })
        let dev = try #require(sessions.summaries.first { $0.id == devSession })
        fixture.harness.sessions.publish([mac, moved])
        #expect(await eventually { sessions.summaries.count == 3 })
        for id in ["s-mac", devSession, "s-moved"] { sessions.toggleFavourite(id) }
        fixture.server.sessions.publish([dev, moved])
        #expect(await eventually { fixture.place.places.listedSessions?.map(\.id) == [devSession, "s-moved"] })

        let new = summary("s-new", title: "Start over", in: fixture.harness.root, updated: 300)
        fixture.harness.sessions.publish([new])
        #expect(await eventually { sessions.summaries.map(\.id) == ["s-new", devSession, "s-moved"] })
        #expect(sessions.favourites == [devSession, "s-moved"])
    }

    @Test("A renamed session keeps its new title when another machine's list comes")
    func renameOutlivesOtherPlacesNews() async throws {
        let fixture = try await fixture()
        let sessions = fixture.sessions
        await sessions.rename("s-mac", to: "Reattach after an ssh drop")
        let dev = try #require(sessions.summaries.first { $0.id == devSession })
        let more = summary("s-more", title: "More scrollback", in: fixture.server.root, updated: 300)

        fixture.server.sessions.publish([dev, more])
        #expect(await eventually { sessions.summaries.count == 3 })
        let renamed = try #require(sessions.summaries.first { $0.id == "s-mac" })
        #expect(renamed.title == "Reattach after an ssh drop")
        #expect(renamed.titleSource == .custom)
    }

    @Test("A place shown from what the last run kept lists its sessions as they were")
    func cachedPlaceListsItsSessions() async throws {
        let fixture = try await fixture()
        let snapshot = PlaceSnapshot(
            root: fixture.server.root.path(percentEncoded: false),
            home: "/home/dev",
            branch: "main",
            sessions: [summary("s-old", title: "Daemon: one pty per session", in: fixture.server.root, updated: 50)]
        )
        fixture.place.places.showCached(snapshot)
        #expect(fixture.place.places.listedSessions?.map(\.id) == ["s-old"])
        #expect(fixture.place.places.snapshot(home: URL(filePath: "/home/dev")).sessions?.map(\.id) == ["s-old"])
    }
}
