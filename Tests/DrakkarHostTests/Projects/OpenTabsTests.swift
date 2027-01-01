import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct OpenTabsTests {
    private static let project = ProjectID()
    private static let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
    private static let otherDevice = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "two"))

    private static func place(_ name: String, id: UUID? = nil, note: String? = nil, titles: [String]) -> OpenPlace {
        OpenPlace(
            address: id.map { .workspace(project: project, id: $0) } ?? .main(project: project),
            name: name,
            note: note,
            tabs: titles.map { title in
                let agent = OpenTabAgent(agentID: title, agent: .claude, session: nil, title: title, isRunning: false)
                return OpenTab(id: UUID(), title: title, agents: [agent])
            }
        )
    }

    private static func snapshot(_ delivery: EventDelivery?) throws -> OpenTabs? {
        guard case .snapshot(_, let snapshots)? = delivery else {
            Issue.record("No snapshot")
            return nil
        }
        let payload = try #require(snapshots.first?.payload)
        return payload == .null ? nil : try payload.decode(OpenTabs.self)
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func deviceHearsWhatChangedAndThatTheWindowWent(role: HostEngine.Role) async throws {
        let host = InProcessHost(role: role)
        let window = try await host.client(as: role == .server ? .socket : .window)
        let device = try await host.client(as: Self.device)
        var news = await device.events([.openTabs]).makeAsyncIterator()
        #expect(try Self.snapshot(try await news.next()) == nil)

        let main = Self.place("main", titles: ["Totals", "Totals 2"])
        var form = Self.place("form", id: UUID(), note: "done", titles: ["form"])
        let first = OpenTabs(places: [main, form])
        for _ in 0..<2 { try await HostProjects(client: window).tell(first) }
        form.note = "merged"
        try await HostProjects(client: window).tell(OpenTabs(places: [main, form]))
        let turned = OpenTabs(places: [form, main])
        try await HostProjects(client: window).tell(turned)

        for expected in [HostEventBody.openTabs(first), .openPlace(form), .openTabs(turned)] {
            guard case .event(let event)? = try await news.next() else {
                Issue.record("Not told")
                return
            }
            #expect(event.body == expected)
        }
        let late = try await host.client(as: Self.otherDevice)
        var lateNews = await late.events([.openTabs]).makeAsyncIterator()
        #expect(try Self.snapshot(try await lateNews.next()) == turned)

        await window.disconnect()
        guard case .event(let gone)? = try await news.next() else {
            Issue.record("Not told")
            return
        }
        #expect(gone.body == .openTabs(nil))
    }

    @Test func aRepeatOnTheNextConnectionIsHeardAgain() async throws {
        let host = InProcessHost(role: .server)
        let list = OpenTabs(places: [Self.place("main", titles: ["Totals"])])
        let call = ProjectsCall.tellTabs(list)
        let method = RPCMethod<ProjectsCall, Empty>(call.method, changesState: call.changesState)
        let key = UUID()
        for _ in 0..<2 {
            let window = try await host.client(as: .socket)
            _ = try await window.call(method, call, requestKey: method.changesState ? key : nil)
            #expect(await host.engine.isolated { $0.openTabs.shown } == list)
            await window.disconnect()
            #expect(await eventually { await host.engine.isolated { $0.openTabs.shown == nil } })
        }
    }

    @Test func aDeviceTellsNoTabs() async throws {
        let host = InProcessHost()
        let device = try await host.client(as: Self.device)
        await #expect(throws: HostError.unauthorized) {
            try await HostProjects(client: device).tell(OpenTabs(places: []))
        }
        #expect(await host.engine.isolated { $0.openTabs.shown == nil })
    }

    @Test func theFirstOfTwoWindowsIsListenedToUntilItGoes() async throws {
        let host = InProcessHost(role: .server)
        let windows = [try await host.client(as: .socket), try await host.client(as: .socket)]
        let lists = ["one", "two"].map { OpenTabs(places: [Self.place($0, titles: [$0])]) }
        for (window, list) in zip(windows, lists) { try await HostProjects(client: window).tell(list) }
        #expect(await host.engine.isolated { $0.openTabs.shown } == lists[0])
        try await HostProjects(client: windows[0]).tell(nil)
        #expect(await host.engine.isolated { $0.openTabs.shown } == lists[1])
        try await HostProjects(client: windows[0]).tell(lists[0])
        await windows[1].disconnect()
        #expect(await eventually { await host.engine.isolated { $0.openTabs.shown } == lists[0] })
    }

    @Test func aPlaceOrAgentOfANewerWindowIsLeftOut() throws {
        let known = Self.place("main", titles: ["Totals"])
        var told = try JSONValue(encoding: OpenTabs(places: [known, known]))
        guard case .object(var list) = told, case .array(var places)? = list["places"],
            case .object(var newer) = places[1]
        else {
            Issue.record("Another form: \(told)")
            return
        }
        newer["address"] = .object(["planet": .object([:])])
        places[1] = .object(newer)
        list["places"] = .array(places)
        told = .object(list)
        #expect(try told.decode(OpenTabs.self) == OpenTabs(places: [known]))
    }
}
