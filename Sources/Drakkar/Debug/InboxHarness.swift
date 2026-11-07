import DrakkarCore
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
        let watcher = SystemFileWatcher()
        let trash = FileFlowStore.trash(into: root.appending(path: ".inbox-trash", directoryHint: .isDirectory))
        let agent = AutomationLaunchAgent(
            bundleID: "dev.drakkar.harness",
            launchAgents: root.appending(path: ".inbox-launch-agents", directoryHint: .isDirectory),
            program: "/usr/bin/true",
            control: SystemLaunchControl(processes: runner)
        )
        return AutomationServices(
            folder: folder,
            store: FileAutomationStore(folder: folder, watcher: watcher, trash: trash),
            connections: ConnectionsConfig(folder: folder, keychain: ThrowawayKeychain()),
            background: AutomationBackgroundControl(
                folder: folder,
                agent: agent,
                ownsJob: false,
                processes: runner,
                program: "/usr/bin/true"
            ),
            launchAgent: agent,
            isFromApp: false,
            usesStandardFolder: false,
            client: MCPClient(clientVersion: "0.0.0"),
            processes: runner,
            home: root,
            trash: trash
        )
    }

    /// Writes the sample automations and results, and opens the Inbox over `project`.
    static func fill(_ store: AppStore, project: ProjectStore) {
        guard let support = store.inbox.supportFolder else { return }
        let morning = UUID()
        let chats = UUID()
        let path = FilePaths.plainPath(of: project.project.root)
        Task {
            _ = try? await store.automations.create(
                InboxSample.morningLogs(id: morning, project: path),
                prompt: "Logs."
            )
            _ = try? await store.automations.create(InboxSample.chatRequests(id: chats), prompt: "Chats.")
            await store.automations.refresh()
            let now = Date()
            var items = InboxSample.items(morning: morning, chats: chats, project: path, now: now)
            // `DRAKKAR_HARNESS_INBOX_ITEM=<title>`: the reports of problems too, and the item of that title shown.
            let shown = ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_INBOX_ITEM"]
            if shown != nil {
                items += [
                    InboxSample.problemsReport(morning: morning, project: path, now: now),
                    InboxSample.agentsReport(morning: morning, project: path, now: now),
                    InboxSample.problemNoProject(chats: chats, now: now),
                ]
            }
            for item in items { try? InboxFolder(folder: support).write(item) }
            await store.inbox.reload()
            project.openInbox()
            if let shown, let item = items.first(where: { $0.title == shown }) { store.inbox.show(item.id) }
        }
    }
}
