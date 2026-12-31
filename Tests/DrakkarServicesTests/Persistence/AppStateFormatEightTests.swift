import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("App state of format 8, its dates in ISO 8601", .hangGuard)
struct AppStateFormatEightTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/DataFiles", directoryHint: .isDirectory)
    private static let shop = URL(filePath: "/Users/me/code/shop/", directoryHint: .isDirectory)
    private static let docs = URL(filePath: "/Users/me/code/docs/", directoryHint: .isDirectory)
    private static let server = URL(filePath: "/srv/code/shop/", directoryHint: .isDirectory)

    private static func at(_ index: Int) -> Date {
        Date(timeIntervalSince1970: Double(1_778_307_200_125 + index * 250) / 1000)
    }

    private static func pane(_ session: String, in folder: URL, _ index: Int) -> PaneLayout {
        .pane(PaneState(kind: .claude, directory: folder, sessionID: session, lastActivity: at(index)))
    }

    private static func workspaces(of folder: URL, _ index: Int) -> [WorkspaceLayout] {
        let inner = SplitLayout(
            axis: .stacked,
            ratio: 0.3,
            first: pane("a-\(index)", in: folder, index),
            second: .pane(PaneState(kind: .shell, directory: folder))
        )
        let outer = SplitLayout(
            axis: .sideBySide,
            first: .split(inner),
            second: pane("b-\(index)", in: folder, index + 1)
        )
        return [
            WorkspaceLayout(
                path: folder,
                tabs: [
                    TabLayout(title: "Split", content: .split(outer)),
                    TabLayout(content: pane("c-\(index)", in: folder, index + 2), inBackground: true),
                ],
                selectedTab: 1
            )
        ]
    }

    private static func layout(of root: URL, _ index: Int) -> ProjectLayout {
        ProjectLayout(
            root: root,
            workspaces: workspaces(of: root, index),
            selectedWorkspace: root,
            places: [
                PlaceLayout(hostId: "host-1", root: server, workspaces: workspaces(of: server, index + 3)),
                PlaceLayout(hostId: "host-2", root: server, workspaces: []),
            ],
            shownPlace: "host-1"
        )
    }

    private static let everyDate: AppState = {
        let old = Project(root: URL(filePath: "/Users/me/code/old/", directoryHint: .isDirectory), lastOpened: at(20))
        let session = ScratchSessionRecord(
            id: "s-1",
            agent: .codex,
            folder: server,
            machine: HostID(rawValue: "host-1"),
            known: ScratchSessionTitle(title: "Why is apt locked", date: at(23))
        )
        return AppState(
            projects: [Project(root: docs, lastOpened: at(18)), Project(root: shop, lastOpened: at(19))],
            windows: [WindowLayout(projects: [layout(of: shop, 0)]), WindowLayout(projects: [layout(of: docs, 6)])],
            closedProjects: [layout(of: old.root, 12)],
            scratch: ScratchState(sessions: [session]),
            trashedProjects: [TrashedProjectRecord(project: old, index: 1, purgeAt: at(21), stays: old)]
        )
    }()

    private static func ofVersionSeven(_ state: AppState) throws -> JSONValue {
        let rename = { (place: JSONValue) -> JSONValue in
            guard case .object(var fields) = place else { return place }
            fields["hostId"] = fields.removeValue(forKey: "hostID")
            return .object(fields)
        }
        let json = try JSONValue(encoding: state)
            .changed(at: "windows.*.projects.*.places.*", rename)
            .changed(at: "closedProjects.*.places.*", rename)
        guard case .object(var fields) = json else { return json }
        fields["version"] = 7
        return .object(fields)
    }

    private static func json(of file: URL) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
    }

    private static func names(in folder: TempFolder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false)).sorted()
    }

    @Test("Every date and place of a file of version 7 reads the same; it is written over once, its copy beside it")
    func everyDateOfVersionSeven() async throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "state.json")
        let before = try Self.ofVersionSeven(Self.everyDate)
        #expect(OldLayout(in: [before]).keys == ["hostId"])
        #expect(OldLayout(in: [before]).dates.count == 23)
        try JSONEncoder().encode(before).write(to: file)
        let original = try Data(contentsOf: file)

        let support = AppSupportFolder(url: folder.url)
        let read = try #require(try await FileAppStateStore(folder: support).load())
        #expect(read == Self.everyDate)
        #expect(read.projects.lastOpenedFirst.map(\.root) == [Self.shop, Self.docs])
        #expect(try Data(contentsOf: file) == original)

        try await FileAppStateStore(folder: support).save(read)
        #expect(OldLayout(in: [try Self.json(of: file)]) == OldLayout(in: []))
        #expect(try Self.names(in: folder) == ["state.json", "state.v7.json"])
        let copy = folder.url.appending(path: "state.v7.json")
        #expect(try Data(contentsOf: copy) == original)

        let written = try Data(contentsOf: file)
        let again = try #require(try await FileAppStateStore(folder: support).load())
        #expect(again == Self.everyDate)
        try await FileAppStateStore(folder: support).save(again)
        #expect(try Data(contentsOf: file) == written)
        #expect(try Data(contentsOf: copy) == original)
        #expect(try Self.names(in: folder) == ["state.json", "state.v7.json"])
    }

    private struct Pane: Hashable {
        var folder: String?
        var session: String?
        var active: Double?
    }

    private static func panes(in value: JSONValue) -> [Pane] {
        switch value {
        case .array(let items): return items.flatMap(panes)
        case .object(let fields):
            guard let pane = fields["pane"] else {
                return fields.sorted { $0.key < $1.key }.flatMap { panes(in: $0.value) }
            }
            return [
                Pane(
                    folder: pane["directory"]?.stringValue,
                    session: pane["sessionID"]?.stringValue,
                    active: pane["lastActivity"]?.doubleValue
                )
            ]
        default: return []
        }
    }

    @Test(
        "What each release left opens with every pane of its splits and tabs, its projects and their order",
        arguments: ["v0.4.0", "v0.5.0", "v0.6.0", "v0.7.0", "v0.10.0", "v0.11.1", "v0.12.0"]
    )
    func releasedPanes(_ release: String) async throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: "state.json")
        try FileManager.default.copyItem(at: Self.fixtures.appending(path: "\(release)/state.json"), to: file)
        let before = try Self.json(of: file)
        let state = try #require(try await FileAppStateStore(file: file).load())
        let read = try JSONValue(encoding: state)
        #expect(Self.panes(in: read) == Self.panes(in: before))
        let opened = { (state: JSONValue) in state["projects"]?.arrayValue?.map { $0["lastOpened"]?.doubleValue } }
        #expect(opened(read) == opened(before))
        #expect(read["projects"]?.arrayValue?.map { $0["root"] } == before["projects"]?.arrayValue?.map { $0["root"] })
    }

    @Test("A broken file of version 8 is set aside, and the next save makes a new one beside it")
    func broken() async throws {
        let folder = try TempFolder()
        let text = #"{"version": 8, "projects": [], "groups": [], "windows": 7}"#
        let file = try folder.write(text, to: "state.json")
        let store = FileAppStateStore(file: file)
        await #expect(throws: PersistenceError.self) { try await store.load() }
        try await store.save(AppState())
        #expect(try Self.names(in: folder) == ["state.broken.json", "state.json"])
        #expect(
            try String(contentsOf: folder.url.appending(path: "state.broken.json"), encoding: .utf8) == text
        )
    }
}
