#if DEBUG
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import Foundation

/// The automations of the `inbox` state of the window harness: a data folder of its own, and no job or real program.
@MainActor
enum InboxHarnessServices {
    private static func folder(root: URL) -> AppSupportFolder {
        AppSupportFolder(url: root.appending(path: ".inbox-support", directoryHint: .isDirectory))
    }

    /// The services over the harness's own folder.
    static func make(root: URL) -> AutomationServices {
        let folder = folder(root: root)
        let runner = SystemProcessRunner()
        let trash = FileFlowStore.trash(into: root.appending(path: ".inbox-trash", directoryHint: .isDirectory))
        let agent = AutomationLaunchAgent(
            bundleID: "dev.drakkar.harness",
            launchAgents: root.appending(path: ".inbox-launch-agents", directoryHint: .isDirectory),
            program: "/usr/bin/true",
            control: SystemLaunchControl(processes: runner)
        )
        let client = HarnessAutomations.client(folder: folder, trash: trash)
        let connections = ConnectionsConfig(folder: folder, keychain: ThrowawayKeychain())
        let mcp = MCPClient(clientVersion: "0.0.0")
        return AutomationServices(
            folder: folder,
            host: HostAutomations(client: client),
            inbox: HostInbox(client: client),
            connections: connections,
            background: AutomationBackgroundControl(
                agent: agent,
                ownsJob: false,
                processes: runner,
                program: "/usr/bin/true"
            ),
            launchAgent: agent,
            isFromApp: false,
            usesStandardFolder: false,
            client: mcp,
            agentChanges: AgentChangeLog(folder: folder),
            toldChanges: AutomationChangeLog(folder: folder),
            callJournal: ConnectionCallJournal(folder: folder),
            knownHosts: SSHKnownHosts(folder: folder, processes: runner),
            sshRunner: SSHConnectionRunner(folder: folder, connections: connections, processes: runner),
            sessionFolder: AutomationSessionFolder(folder: folder),
            home: root,
            gateway: MacConnectionGateway(folder: folder, config: connections, client: mcp, processes: runner),
            signIns: connections.signIns,
            renameQueue: SignInRenameQueue(folder: folder)
        )
    }

    /// Writes the sample automations and results, starts the tasks of the one with a project, and opens the Inbox
    /// over `project`.
    ///
    /// `DRAKKAR_HARNESS_INBOX_ITEM=<title>` shows the item of that title, a failed run's by its explanation's;
    /// `DRAKKAR_HARNESS_INBOX_ANSWER=<label>` then answers the question shown.
    static func fill(_ store: AppStore, project: ProjectStore) {
        guard let support = store.inbox.supportFolder else { return }
        let morning = UUID()
        let chats = UUID()
        let check = UUID()
        let root = project.project.root
        let path = FilePaths.plainPath(of: root)
        let other = FilePaths.plainPath(
            of: root.deletingLastPathComponent().appending(path: "Primrose", directoryHint: .isDirectory)
        )
        Task {
            let automations = store.automations
            _ = try? await automations.create(
                InboxSample.morningLogs(id: morning, project: path, tools: [AutomationInboxTools.startTaskName]),
                prompt: "Logs."
            )
            _ = try? await automations.create(InboxSample.chatRequests(id: chats), prompt: "Chats.")
            _ = try? await automations.create(InboxSample.siteCheck(id: check, project: other), prompt: "Check.")
            await automations.refresh()
            await startTasks(store, of: morning, support: support)
            let now = Date()
            let items =
                InboxSample.items(morning: morning, chats: chats, project: path, now: now) + [
                    InboxSample.agentsReport(morning: morning, project: path, now: now),
                    InboxSample.problemsReport(morning: morning, project: path, now: now),
                    InboxSample.problemNoProject(chats: chats, now: now),
                    InboxSample.blockedRun(check: check, project: other, now: now),
                ]
            let folder = InboxFolder(folder: support.url)
            for item in items { try? folder.write(item) }
            await store.inbox.reload()
            project.openInbox()
            let environment = ProcessInfo.processInfo.environment
            guard let shown = environment["DRAKKAR_HARNESS_INBOX_ITEM"],
                let item = store.inbox.items.first(where: {
                    $0.title == shown || automations.failureExplanation(of: $0)?.title == shown
                })
            else { return }
            store.inbox.show(item.id)
            if let label = environment["DRAKKAR_HARNESS_INBOX_ANSWER"] {
                _ = await store.inbox.answer(item.id, label: label)
            }
        }
    }

    /// Has a run of `automation` ask for its tasks as a running agent does: those with a place start in workspaces of
    /// their own, and the one asked for last waits in the queue.
    private static func startTasks(_ store: AppStore, of automation: UUID, support: AppSupportFolder) async {
        let runID = UUID()
        try? AutomationRunStore(folder: support.url).write(
            AutomationRun(id: runID, automationID: automation, status: .running, startedAt: Date())
        )
        let requests = AutomationRequestFolder(folder: support.url)
        func ask(_ task: InboxSample.AskedTask) {
            let request = AutomationTaskRequest(runID: runID, title: task.title, prompt: task.prompt)
            _ = try? requests.submit(.startTask(request), now: Date())
        }
        // The requests are read in no set order: the queued one is asked for once the others hold the places.
        InboxSample.runningTasks.forEach(ask)
        await store.inbox.takeRequests()
        ask(InboxSample.queuedTask)
        await store.inbox.takeRequests()
    }
}
#endif
