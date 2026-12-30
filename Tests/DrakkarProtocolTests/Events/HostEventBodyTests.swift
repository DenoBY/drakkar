import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

/// Each typed event is on the wire as the host told it before events were typed: the JSON below was taken from the
/// events the untyped producers built, so old and new hosts and clients read each other.
struct HostEventBodyTests {
    static let first = uuid(0x11)
    static let second = uuid(0x22)
    static let at = Timestamp(rawValue: 1_700_000_000_123)
    static let workspace = AgentWorkspace(project: "/p", folder: "/p/w")
    static let project = URL(filePath: "/p/", directoryHint: .isDirectory)
    static let folder = URL(filePath: "/p/w/", directoryHint: .isDirectory)
    static let hookNotice = AgentNotice.event(
        AgentEvent(
            agent: .claude,
            paneID: "pane-1",
            sessionID: "s-1",
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000.5),
            cwd: URL(filePath: "/p/w"),
            kind: .working(activity: "Edit")
        )
    )
    static let usage = AgentUsage(
        model: "Opus 5.5",
        context: .init(usedTokens: 1200, windowSize: 200_000, percent: 1),
        costUSD: 0.25
    )

    /// A typed event, its topic, and the JSON of the event the untyped producer told.
    struct Sample: Sendable, CustomTestStringConvertible {
        let name: String
        let topic: EventTopic
        let body: HostEventBody
        let json: String

        var testDescription: String { name }
    }

    private static let scratch = OpenPlace(
        address: nil,
        name: "Scratch",
        note: nil,
        tabs: [
            OpenTab(
                id: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID(),
                title: "Trip",
                agents: [OpenTabAgent(agentID: nil, agent: .codex, session: "s-1", title: "Trip", isRunning: false)]
            )
        ]
    )

    static let samples: [Sample] = [
        Sample(
            name: "hook",
            topic: .agents,
            body: .agentNotice(Self.hookNotice, source: "/hook"),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"/hook","payload":{"event":{"_0":{"agent":"claude","cwd":"file:///p/w","kind":{"working":{"activity":"Edit"}},"paneID":"pane-1","receivedAt":721692800.5,"sessionID":"s-1"}}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agents"}"#
        ),
        Sample(
            name: "statusline",
            topic: .agents,
            body: .agentNotice(.usage(agentID: "pane-1", agent: .claude, Self.usage), source: "/statusline"),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"/statusline","payload":{"usage":{"_2":{"context":{"percent":1,"usedTokens":1200,"windowSize":200000},"costUSD":0.25,"model":"Opus 5.5"},"agent":"claude","agentID":"pane-1"}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agents"}"#
        ),
        Sample(
            name: "turn",
            topic: .agents,
            body: .agentNotice(
                .turn(agentID: "pane-1", .launched(withPrompt: true, session: "s-1"), origin: "conn-1"),
                source: "agent.turn"
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"agent.turn","payload":{"turn":{"_1":{"launched":{"session":"s-1","withPrompt":true}},"agentID":"pane-1","origin":"conn-1"}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agents"}"#
        ),
        Sample(
            name: "posted",
            topic: .notices,
            body: .notice(
                .posted(
                    HostNotice(
                        id: Self.first,
                        seq: 3,
                        at: Self.at,
                        kind: .done,
                        subject: "a",
                        agent: .claude,
                        agentID: "pane-1"
                    )
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"posted","payload":{"posted":{"_0":{"agent":"claude","agentID":"pane-1","at":1700000000123,"id":"11111111-1111-1111-1111-111111111111","kind":"done","seq":3,"subject":"a"}}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"notices"}"#
        ),
        Sample(
            name: "dismissed",
            topic: .notices,
            body: .notice(.dismissed(ids: [Self.first, Self.second], seq: 9)),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"dismissed","payload":{"dismissed":{"ids":["11111111-1111-1111-1111-111111111111","22222222-2222-2222-2222-222222222222"],"seq":9}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"notices"}"#
        ),
        Sample(
            name: "awake",
            topic: .machine,
            body: .awake(AwakeStatus(enabled: true, canHold: true, holding: false, agents: 2, runs: 0)),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"power.status","payload":{"agents":2,"canHold":true,"enabled":true,"holding":false,"runs":0},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"machine"}"#
        ),
        Sample(
            name: "synced",
            topic: .flows,
            body: .flowsSynced(version: "v3"),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"synced","payload":"v3","runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"flows"}"#
        ),
        Sample(
            name: "proposed",
            topic: .flows,
            body: .flowProposed(
                FlowProposal(
                    id: Self.first,
                    agent: .claude,
                    agentID: "pane-1",
                    workspace: Self.workspace,
                    at: Self.at,
                    change: .createFlow(name: "Ship")
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"proposed","payload":{"agent":"claude","agentID":"pane-1","at":1700000000123,"change":{"createFlow":{"name":"Ship"}},"id":"11111111-1111-1111-1111-111111111111","workspace":{"folder":"/p/w","project":"/p"}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"flows"}"#
        ),
        Sample(
            name: "taken",
            topic: .flows,
            body: .flowProposalsTaken(FlowProposalsTakeParams(ids: [Self.first])),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"taken","payload":{"ids":["11111111-1111-1111-1111-111111111111"]},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"flows"}"#
        ),
        Sample(
            name: "started",
            topic: .agentStarts,
            body: .agentStarted(
                HostStartedAgent(
                    agentID: "pane-2",
                    agent: .claude,
                    workspace: Self.workspace,
                    session: TerminalSessionID(rawValue: "t-1"),
                    sessionID: "s-2",
                    requester: "pane-1"
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"started","payload":{"agent":"claude","agentID":"pane-2","requester":"pane-1","session":"t-1","sessionID":"s-2","workspace":{"folder":"/p/w","project":"/p"}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "forgotten",
            topic: .agentStarts,
            body: .agentForgotten,
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"forgotten","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "waiting",
            topic: .agentStarts,
            body: .setupWaiting(
                HostSetupWait(
                    workspace: "/p/w",
                    project: "/p",
                    commands: WorkspaceCommands(setup: "make", teardown: nil),
                    origin: .agent(.claude)
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"waiting","payload":{"commands":{"files":{},"setup":"make"},"origin":{"agent":{"_0":"claude"}},"project":"/p","workspace":"/p/w"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "settled",
            topic: .agentStarts,
            body: .setupSettled,
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"settled","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "setupRunning",
            topic: .agentStarts,
            body: .setupRunning(HostRunningSetup(workspace: "/p/w", isFull: true, command: "make all")),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"setupRunning","payload":{"command":"make all","isFull":true,"workspace":"/p/w"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "setupEnded",
            topic: .agentStarts,
            body: .setupEnded,
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"setupEnded","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "settingsSave",
            topic: .agentStarts,
            body: .settingsSave(
                AgentSettingsSave(
                    id: Self.first,
                    agentID: "pane-1",
                    arguments: ["setup": .string("make"), "ports": .number(2)],
                    client: "conn-1"
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"settingsSave","payload":{"agentID":"pane-1","arguments":{"ports":2,"setup":"make"},"client":"conn-1","id":"11111111-1111-1111-1111-111111111111"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agentStarts"}"#
        ),
        Sample(
            name: "created",
            topic: .workspaces,
            body: .workspaceListed(
                .created,
                WorkspaceListEvent(project: Self.project, workspace: Self.folder, origin: "conn-1")
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"created","payload":{"origin":"conn-1","project":"file:///p/","workspace":"file:///p/w/"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "removed",
            topic: .workspaces,
            body: .workspaceListed(
                .removed,
                WorkspaceListEvent(project: Self.project, workspace: Self.folder, origin: nil)
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"removed","payload":{"project":"file:///p/","workspace":"file:///p/w/"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "retiring",
            topic: .workspaces,
            body: .delete(
                .retiring(
                    DeleteRetiring(
                        id: Self.first,
                        project: Self.project,
                        workspace: Self.folder,
                        name: "ws-1",
                        caller: "pane-1",
                        folders: [Self.folder],
                        batch: Self.second
                    )
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace.delete.retiring","payload":{"retiring":{"_0":{"batch":"22222222-2222-2222-2222-222222222222","caller":"pane-1","folders":["file:///p/w/"],"id":"11111111-1111-1111-1111-111111111111","name":"ws-1","project":"file:///p/","workspace":"file:///p/w/"}}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "ended",
            topic: .workspaces,
            body: .delete(
                .ended(
                    DeleteEnded(
                        project: Self.project,
                        workspace: Self.folder,
                        name: "w",
                        caller: "pane-1",
                        folders: [],
                        outcome: .kept(DeleteRefusal(reason: "Busy."))
                    )
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace.delete.ended","payload":{"ended":{"_0":{"caller":"pane-1","folders":[],"name":"w","outcome":{"kept":{"_0":{"reason":"Busy."}}},"project":"file:///p/","workspace":"file:///p/w/"}}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "purged",
            topic: .workspaces,
            body: .trashPurged(TrashPurge(batches: [Self.second], result: PurgeResult())),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace.trash.purged","payload":{"batches":["22222222-2222-2222-2222-222222222222"],"result":{"erased":[],"failures":[],"teardowns":[]}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "restored",
            topic: .workspaces,
            body: .trashRestored(
                TrashRestored(
                    batch: Self.second,
                    projects: [URL(filePath: "/p/", directoryHint: .isDirectory)],
                    folders: [URL(filePath: "/p/w/", directoryHint: .isDirectory)],
                    isWhole: true
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace.trash.restored","payload":{"batch":"22222222-2222-2222-2222-222222222222","folders":["file:///p/w/"],"isWhole":true,"projects":["file:///p/"]},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "groups",
            topic: .workspaces,
            body: .changed(.workspaces, kind: "workspace.groups.change", origin: "conn-1"),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace.groups.change","payload":{"origin":"conn-1"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "groupsByHost",
            topic: .workspaces,
            body: .changed(.workspaces, kind: "workspace.groups.change", origin: nil),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace.groups.change","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"workspaces"}"#
        ),
        Sample(
            name: "backlog",
            topic: .backlog,
            body: .changed(.backlog, kind: "backlog.change", origin: "conn-1"),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"backlog.change","payload":{"origin":"conn-1"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"backlog"}"#
        ),
        Sample(
            name: "backlogNote",
            topic: .backlog,
            body: .changed(.backlog, kind: "workspace", origin: nil),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"workspace","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"backlog"}"#
        ),
        Sample(
            name: "git",
            topic: .git,
            body: .changed(.git, kind: "git.add", origin: nil),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"git.add","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"git"}"#
        ),
        Sample(
            name: "inbox",
            topic: .inbox,
            body: .folderChanged(on: .inbox),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"changed","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"inbox"}"#
        ),
        Sample(
            name: "call",
            topic: .connections,
            body: .connectionCall(
                ConnectionCallNews(connection: "linear", at: Self.at, failure: nil, caller: "pane-1")
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"connection.call","payload":{"at":1700000000123,"caller":"pane-1","connection":"linear","ok":true},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"connections"}"#
        ),
        Sample(
            name: "signIn",
            topic: .connectionSignIns,
            body: .connectionSignIn(.none(of: "linear")),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"connection.signIn","payload":{"connection":"linear","status":{"signedOut":{}}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"connectionSignIns"}"#
        ),
        Sample(
            name: "connectionsChanged",
            topic: .connectionBook,
            body: .connectionsChanged(
                ConnectionBookChange(renames: [ConnectionRename(from: "a", to: "ops.a")], origin: "c1")
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"connection.changed","payload":{"origin":"c1","renames":[{"from":"a","to":"ops.a"}]},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"connectionBook"}"#
        ),
        Sample(
            name: "connectionAsked",
            topic: .connectionBook,
            body: .connectionsChanged(
                ConnectionBookChange(asked: AgentRequestNews(request: first, agentID: "pane-1"))
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"connection.changed","payload":{"asked":{"agentID":"pane-1","request":"11111111-1111-1111-1111-111111111111"},"renames":[]},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"connectionBook"}"#
        ),
        Sample(
            name: "connectionDeleted",
            topic: .connectionBook,
            body: .connectionDeleted(ConnectionDeletion(until: Self.at, by: nil, origin: nil)),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"connection.deleted","payload":{"until":1700000000123},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"connectionBook"}"#
        ),
        Sample(
            name: "askAppeared",
            topic: .pendingAsks,
            body: .askAppeared(
                PendingAsk(
                    id: Self.first,
                    agent: .claude,
                    seat: AgentSeat(pane: "pane-1", session: "s-1"),
                    subagentID: "a1",
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000.5),
                    content: .permission(
                        PendingAsk.Permission(
                            tool: "Bash",
                            purpose: "Look",
                            subject: .command(PendingAsk.Text("ls")),
                            suggestions: [PendingAsk.Suggestion(id: "0", title: "Always")]
                        )
                    ),
                    offers: [.allow, .deny]
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"appeared","payload":{"agent":"claude","content":{"kind":"permission","permission":{"purpose":"Look","subject":{"command":{"lineCount":1,"text":"ls"},"kind":"command"},"suggestions":[{"id":"0","title":"Always"}],"tool":"Bash"}},"id":"11111111-1111-1111-1111-111111111111","isCut":false,"isHiddenInTerminal":false,"offers":["allow","deny"],"receivedAt":721692800.5,"seat":{"pane":"pane-1","session":"s-1"},"subagentID":"a1"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"pendingAsks"}"#
        ),
        Sample(
            name: "askClosed",
            topic: .pendingAsks,
            body: .askClosed(nil),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"closed","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"pendingAsks"}"#
        ),
        Sample(
            name: "askAnswered",
            topic: .pendingAsks,
            body: .askClosed(PendingAskEnd(place: "MacBook Pro", answer: .allow)),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"closed","payload":{"answer":"allow","place":"MacBook Pro"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"pendingAsks"}"#
        ),
        Sample(
            name: "connectionDeleteEnded",
            topic: .connectionBook,
            body: .connectionDeleteEnded(ConnectionDeleteEnd(undone: true)),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"connection.delete.ended","payload":{"undone":true},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"connectionBook"}"#
        ),
        Sample(
            name: "devices",
            topic: .devices,
            body: .devices(Self.devices),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"state","payload":{"devices":[{"addedAt":1,"id":"a","isConnected":true,"kind":"iPhone","lastSeen":2,"name":"iPhone 17"}],"leaving":[{"id":"b","isRelayTold":false,"kind":"iPad","name":"Old","removedAt":3,"untoldServers":["dev-1"]}],"pairing":{"asking":{"code":"0042","expires":4,"kind":"iPhone","model":"iPhone 17","request":"11111111-1111-1111-1111-111111111111"}},"trouble":{"keysRefused":{"reason":"No."}}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"devices"}"#
        ),
        Sample(
            name: "servers",
            topic: .servers,
            body: .servers([ServerOfMac(name: "dev-1", link: "ab", relay: "cd")]),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"state","payload":[{"link":"ab","name":"dev-1","relay":"cd"}],"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"servers"}"#
        ),
        Sample(
            name: "limits",
            topic: .limits,
            body: .limits([AgentLimits(agent: .codex, fiveHour: nil, week: AgentUsage.Limit(percent: 7))]),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"state","payload":[{"agent":"codex","week":{"percent":7}}],"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"limits"}"#
        ),
        Sample(
            name: "titled",
            topic: .agents,
            body: .agentNotice(
                .titled(agentID: "pane-1", session: "s-1", SessionTitle(text: "Cart", source: .custom)),
                source: "session.title"
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"session.title","payload":{"titled":{"_2":{"source":{"custom":{}},"text":"Cart"},"agentID":"pane-1","session":"s-1"}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"agents"}"#
        ),
        Sample(
            name: "no window",
            topic: .openTabs,
            body: .openTabs(nil),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"state","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"openTabs"}"#
        ),
        Sample(
            name: "open tabs",
            topic: .openTabs,
            body: .openTabs(OpenTabs(places: [Self.scratch])),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"state","payload":{"places":[{"name":"Scratch","tabs":[{"agents":[{"agent":"codex","isRunning":false,"session":"s-1","title":"Trip"}],"id":"11111111-1111-1111-1111-111111111111","title":"Trip"}]}]},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"openTabs"}"#
        ),
        Sample(
            name: "open place",
            topic: .openTabs,
            body: .openPlace(Self.scratch),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"place","payload":{"name":"Scratch","tabs":[{"agents":[{"agent":"codex","isRunning":false,"session":"s-1","title":"Trip"}],"id":"11111111-1111-1111-1111-111111111111","title":"Trip"}]},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"openTabs"}"#
        ),
        Sample(
            name: "setup of a workspace",
            topic: .setups,
            body: .setup(
                SetupOfWorkspace(
                    project: ProjectID(rawValue: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()),
                    id: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID(),
                    setup: WorkspaceSetup(endedWith: .failed(status: 7), holdsAgent: true)
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"setup","payload":{"id":"11111111-1111-1111-1111-111111111111","project":"11111111-1111-1111-1111-111111111111","setup":{"actions":["runAgain","startAgent"],"agent":"held","reason":"It exited with code 7.","state":"failed"}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"setups"}"#
        ),
        Sample(
            name: "no setup any more",
            topic: .setups,
            body: .setupGone,
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"gone","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"setups"}"#
        ),
        Sample(
            name: "terminal of a device",
            topic: .terminals,
            body: .terminalChanged(
                AgentTerminalState(
                    sessionId: TerminalSessionID(rawValue: "t-1"),
                    agentID: "pane-1",
                    controller: TerminalController(device: .iPhone),
                    control: 7,
                    size: TerminalSize(cols: 49, rows: 40)
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"changed","payload":{"agentID":"pane-1","control":7,"controller":{"device":"iPhone"},"sessionId":"t-1","size":{"cols":49,"rows":40}},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"terminals"}"#
        ),
        Sample(
            name: "terminal of a device of no known kind",
            topic: .terminals,
            body: .terminalChanged(
                AgentTerminalState(
                    sessionId: TerminalSessionID(rawValue: "t-1"),
                    agentID: "pane-1",
                    controller: TerminalController(),
                    control: 7
                )
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"changed","payload":{"agentID":"pane-1","control":7,"controller":{},"sessionId":"t-1"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"terminals"}"#
        ),
        Sample(
            name: "terminal of its owner",
            topic: .terminals,
            body: .terminalChanged(
                AgentTerminalState(sessionId: TerminalSessionID(rawValue: "t-1"), agentID: "pane-1", control: 8)
            ),
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"changed","payload":{"agentID":"pane-1","control":8,"sessionId":"t-1"},"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"terminals"}"#
        ),
        Sample(
            name: "terminal closed",
            topic: .terminals,
            body: .terminalClosed,
            json:
                #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"closed","payload":null,"runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"terminals"}"#
        ),
    ]

    static let devices = DevicesState(
        devices: [
            PairedDevice(
                id: "a",
                name: "iPhone 17",
                kind: .iPhone,
                addedAt: Timestamp(rawValue: 1),
                isConnected: true,
                lastSeen: Timestamp(rawValue: 2)
            )
        ],
        leaving: [
            LeavingDevice(
                id: "b",
                name: "Old",
                kind: .iPad,
                removedAt: Timestamp(rawValue: 3),
                isRelayTold: false,
                untoldServers: ["dev-1"]
            )
        ],
        pairing: .asking(
            request: Self.first,
            code: "0042",
            kind: .iPhone,
            model: "iPhone 17",
            expires: Timestamp(rawValue: 4)
        ),
        trouble: .keysRefused(reason: "No.")
    )

    static func event(_ body: HostEventBody) throws -> HostEvent {
        try HostEvent(hostId: HostID(rawValue: "h1"), seq: 7, key: "k", body: body, at: at, runId: first)
    }

    static func json(_ event: HostEvent) throws -> String {
        let encoder = RPCCoding.encoder
        encoder.outputFormatting.insert(.sortedKeys)
        return try #require(String(bytes: encoder.encode(event), encoding: .utf8))
    }

    /// The UUID of `byte` repeated, `11111111-1111-…` for 0x11.
    static func uuid(_ byte: UInt8) -> UUID {
        UUID(uuid: (byte, byte, byte, byte, byte, byte, byte, byte, byte, byte, byte, byte, byte, byte, byte, byte))
    }

    static func decoded(_ json: String) throws -> HostEvent {
        try RPCCoding.decoder.decode(HostEvent.self, from: Data(json.utf8))
    }

    @Test("A typed event goes on the wire as the untyped producer told it", arguments: samples)
    func encodesAsBefore(_ sample: Sample) throws {
        #expect(try Self.json(Self.event(sample.body)) == sample.json)
    }

    @Test("A typed event is in its own topic, and reading it back keeps the topic", arguments: samples)
    func keepsItsTopic(_ sample: Sample) throws {
        #expect(sample.body.topic == sample.topic)
        #expect(try Self.decoded(sample.json).body.topic == sample.topic)
    }

    @Test("What an earlier host told reads as the typed event", arguments: samples)
    func decodesWhatWasTold(_ sample: Sample) throws {
        #expect(try Self.decoded(sample.json).body == sample.body)
    }

    @Test("A kind this build does not know is kept as it came, and goes on unchanged")
    func unknownKindPassesThrough() throws {
        let json =
            #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"pinned","payload":{"by":[1,2.5,null,true]},"#
            + #""runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"notices"}"#
        let event = try Self.decoded(json)
        #expect(event.body == .unknown(.notices, kind: "pinned", payload: ["by": [1, 2.5, nil, true]]))
        #expect(try Self.json(event) == json)
        #expect(try Self.json(Self.event(event.body)) == json)
    }

    @Test("A known kind whose payload does not read is kept as it came")
    func unreadablePayloadIsKept() throws {
        #expect(
            HostEventBody(topic: .agentStarts, kind: "started", payload: "pane-2")
                == .unknown(.agentStarts, kind: "started", payload: "pane-2")
        )
        let dismissed = try JSONValue(encoding: NoticeChange.dismissed(ids: [], seq: 1))
        #expect(
            HostEventBody(topic: .notices, kind: "posted", payload: dismissed)
                == .unknown(.notices, kind: "posted", payload: dismissed)
        )
        #expect(
            HostEventBody(topic: .inbox, kind: "changed", payload: 3) == .unknown(.inbox, kind: "changed", payload: 3)
        )
    }

    @Test("A kind reads only on the topic that tells it")
    func kindReadsWithinItsTopic() {
        #expect(
            HostEventBody(topic: .agentStarts, kind: "synced", payload: "v3")
                == .unknown(.agentStarts, kind: "synced", payload: "v3")
        )
    }

    @Test("An event of a topic this build does not know is kept in its topic, and goes on unchanged")
    func unknownTopicPassesThrough() throws {
        let json =
            #"{"at":1700000000123,"hostId":"h1","key":"k","kind":"git.add","payload":null,"#
            + #""runId":"11111111-1111-1111-1111-111111111111","seq":7,"topic":"places"}"#
        let event = try Self.decoded(json)
        let places = EventTopic(rawValue: "places")
        #expect(event.topic == places)
        #expect(event.body == .unknown(places, kind: "git.add", payload: nil))
        #expect(try Self.json(Self.event(event.body)) == json)
    }
}
