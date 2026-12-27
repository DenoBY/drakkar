import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

@MainActor
@Suite("Closing panes by what runs in them", .hangGuard)
struct PaneForegroundsTests {
    @Test("⌘W on this Mac's pane asks at once when a program runs, and closes it at the prompt")
    func localPane() async throws {
        let harness = Harness()
        let project = await harness.open()
        let local = LocalTerminals()
        let foregrounds = PaneForegrounds(local: local)
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        local.running[pane.id] = .program(pid: nil)
        #expect(foregrounds.ofFocusedPane(in: project) == .program(pid: nil))
        foregrounds.closeFocusedPane(in: project)
        #expect(project.dialog != nil)
        project.dialog = nil
        local.running = [:]
        foregrounds.closeFocusedPane(in: project)
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) == nil)
    }

    @Test("× on a tab with a server's session asks its host first, and remembers what it told")
    func serverTab() async throws {
        let harness = Harness()
        let project = await harness.open()
        let foregrounds = PaneForegrounds(local: LocalTerminals())
        let server = try await ProgramServer()
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        pane.serverSession = ServerSession(id: ProgramTerminals.session, client: server.client)
        #expect(foregrounds.known(in: [tab], unasked: .serverProgram(nil)) == [pane.id: .serverProgram(nil)])
        #expect(foregrounds.known(in: [tab]) == [pane.id: .prompt])
        foregrounds.closeTab(tab, in: project)
        #expect(project.dialog == nil)
        #expect(await eventually { project.dialog != nil })
        #expect(project.tab(id: tab.id) === tab)
        #expect(foregrounds.known(in: [tab]) == [pane.id: .serverProgram("htop")])
        foregrounds.keep([])
        #expect(foregrounds.known(in: [tab]) == [pane.id: .prompt])
    }

    @Test("Panes of no project tell their programs: this Mac's at once, a server's once its host answered")
    func panesWithoutProject() async throws {
        let local = LocalTerminals()
        let foregrounds = PaneForegrounds(local: local)
        let server = try await ProgramServer()
        let shell = PaneModel(kind: .shell, directory: URL(filePath: "/tmp"))
        let remote = PaneModel(kind: .shell, directory: URL(filePath: "/tmp"))
        remote.serverSession = ServerSession(id: ProgramTerminals.session, client: server.client)
        local.running[shell.id] = .program(pid: nil)
        var told: [(foregrounds: [UUID: PaneForeground], hasWaited: Bool)] = []
        foregrounds.ask(about: [shell]) { told.append(($0, $1)) }
        #expect(told.map(\.hasWaited) == [false])
        foregrounds.ask(about: [shell, remote]) { told.append(($0, $1)) }
        #expect(told.count == 1)
        #expect(await eventually { told.count == 2 })
        #expect(told.last?.hasWaited == true)
        let tab = UUID()
        let programs = TabPrograms(
            tabID: tab,
            panes: [shell, remote],
            foregrounds: told.last?.foregrounds ?? [:],
            commandLines: NoCommandLines()
        )
        #expect(programs == TabPrograms(tabID: tab, names: ["htop"], unnamed: 1))
    }

    @Test("⌘W closes no tab the Inbox or another mode hides")
    func hiddenTabs() async throws {
        let harness = Harness()
        let project = await harness.open()
        let foregrounds = PaneForegrounds(local: LocalTerminals())
        let tab = project.tabState.newTab(.shell)
        project.viewState.openInbox()
        foregrounds.closeFocusedPane(in: project)
        #expect(project.tab(id: tab.id) === tab)
        for mode in [WorkMode.sessions, .backlog] {
            project.viewState.show(mode)
            foregrounds.closeFocusedPane(in: project)
            #expect(project.tab(id: tab.id) === tab)
        }
        project.viewState.show(.workspaces)
        foregrounds.closeFocusedPane(in: project)
        #expect(project.tab(id: tab.id) == nil)
    }

    @Test("⌘W does nothing when the Inbox opened while the server's host answered")
    func hiddenMeanwhile() async throws {
        let harness = Harness()
        let project = await harness.open()
        let foregrounds = PaneForegrounds(local: LocalTerminals())
        let server = try await ProgramServer(holds: true)
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        pane.serverSession = ServerSession(id: ProgramTerminals.session, client: server.client)
        foregrounds.closeFocusedPane(in: project)
        #expect(await eventually { server.terminals.asked.withLock { $0 } == 1 })
        project.viewState.openInbox()
        server.terminals.isHeld.withLock { $0 = false }
        #expect(await eventually { foregrounds.known(in: [tab]) == [pane.id: .serverProgram("htop")] })
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) === tab)
    }

    @Test("⌘W does nothing when the focus moved while the server's host answered")
    func focusMoved() async throws {
        let harness = Harness()
        let project = await harness.open()
        let foregrounds = PaneForegrounds(local: LocalTerminals())
        let server = try await ProgramServer(holds: true)
        let tab = project.tabState.newTab(.shell)
        let pane = try #require(tab.focusedPane)
        pane.serverSession = ServerSession(id: ProgramTerminals.session, client: server.client)
        foregrounds.closeFocusedPane(in: project)
        #expect(await eventually { server.terminals.asked.withLock { $0 } == 1 })
        let other = project.tabState.newTab(.shell)
        server.terminals.isHeld.withLock { $0 = false }
        #expect(await eventually { foregrounds.known(in: [tab]) == [pane.id: .serverProgram("htop")] })
        #expect(project.dialog == nil)
        #expect(project.tab(id: tab.id) === tab)
        #expect(project.tab(id: other.id) === other)
    }
}

@MainActor
private final class LocalTerminals: LocalForegrounds {
    var running: [UUID: PaneForeground] = [:]

    func localForeground(ofPane id: UUID) -> PaneForeground { running[id] ?? .prompt }
}

/// A server's host in this process with ``ProgramTerminals``, and a client connected to it.
@MainActor
private final class ProgramServer {
    let terminals: ProgramTerminals
    let client: HostClient
    private let host: LocalHost

    init(holds: Bool = false) async throws {
        terminals = ProgramTerminals(holds: holds)
        host = LocalHost.inProcess(terminals: terminals)
        client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.connect())
    }
}

/// A server's terminals with one session, `s-1`, where `htop` runs; held, its answer waits.
private final class ProgramTerminals: HostTerminals, Sendable {
    static let session = TerminalSessionID(rawValue: "s-1")
    let asked = Mutex(0)
    let isHeld: Mutex<Bool>

    init(holds: Bool) {
        isHeld = Mutex(holds)
    }

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch { .session(Self.session) }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}

    func close(_ session: TerminalSessionID) async throws(HostError) {}

    func list() async -> [TerminalSessionInfo] { [] }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        asked.withLock { $0 += 1 }
        while isHeld.withLock({ $0 }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
        return .program(TerminalProgram(pid: 7, arguments: ["htop"]))
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}
