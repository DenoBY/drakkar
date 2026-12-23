import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// How `Delete` went.
package enum InboxDeleteOutcome: Sendable, Hashable {
    case deleted
    /// The item's session or its task's agent is working: the UI asks, and calls again with `confirmed`.
    case asksFirst
}

/// An item deleted from the Inbox, with what its Undo puts back.
package struct InboxDeletion: Sendable, Hashable {
    package var item: UUID
    package var title: String
    /// The list it was in.
    package var list: InboxView
    /// It was the selected item: Undo selects it again.
    package var wasSelected: Bool
    /// Its place in the queue of tasks, `nil` for an item that was not waiting there.
    package var queuePlace: Int?
}

/// A task of an automation that holds a place of its limit, for the card of a task waiting in the queue.
package struct InboxRunningTask: Sendable, Hashable {
    package var item: UUID
    package var task: InboxStartedTask

    package init(item: UUID, task: InboxStartedTask) {
        self.item = item
        self.task = task
    }
}

/// Why a task waits in the queue: its automation runs as many tasks as it may.
package struct InboxQueueWait: Sendable, Hashable {
    /// The automation's Tasks at once.
    package var limit: Int
    /// The automation's tasks that hold a place now, newest first.
    package var running: [InboxRunningTask]

    package init(limit: Int, running: [InboxRunningTask]) {
        self.limit = limit
        self.running = running
    }
}

/// A task deleted while its agent ran or was on its way, whose place stays taken until that agent is ended.
struct EndingTask: Sendable, Hashable {
    var automation: UUID
    /// The task's workspace, `nil` while it is still being made.
    var path: String?
    var projectPath: String?
    /// The server the task runs on, `nil` for this Mac.
    var server: HostID?
}

extension InboxStore {
    /// `Delete`: the item's file goes to the Trash at once, with Undo.
    ///
    /// A session or a task's agent that works asks first, as for Archive; once confirmed, it is ended. A task in the
    /// queue leaves it; a running task's place frees once its agent is ended.
    ///
    /// - Parameters:
    ///   - id: The item, in the Inbox or in Archive.
    ///   - confirmed: The user said to stop the working session or agent.
    /// - Returns: Whether it went, or the UI has to ask.
    @discardableResult
    package func delete(_ id: UUID, confirmed: Bool = false) -> InboxDeleteOutcome {
        // A server that does not answer takes no Delete: its item stays as it was read.
        guard let item = item(id), services != nil, let target = inbox(of: id) else { return .deleted }
        if deleteStopsAgent(id), !confirmed { return .asksFirst }
        let deletion = moveToTrash(item, from: target)
        endDeletedTasks()
        pumpQueue()
        pickVisible()
        tell(.inboxDeleted(deletion))
        return .deleted
    }

    /// True when Delete of `id` stops an agent, which asks the user first: its session's, or its running task's.
    package func deleteStopsAgent(_ id: UUID) -> Bool {
        let session = sessions?.state(ofItem: id) ?? .noSession
        if session == .busy || session == .needsYou { return true }
        if case .started(let task)? = item(id)?.kind { return task.holdsPlace }
        return false
    }

    /// Ends the item's session and agent, takes it out of the list and the queue here, and its file to the Trash.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - target: The Inbox of its machine.
    /// - Returns: What its Undo puts back.
    func moveToTrash(_ item: InboxItem, from target: HostInbox) -> InboxDeletion {
        let id = item.id
        if (sessions?.state(ofItem: id) ?? .noSession) != .noSession { sessions?.end(ofItem: id) }
        if case .started(var running) = item.kind, running.holdsPlace {
            endingTasks[id] = EndingTask(
                automation: item.automationID,
                path: running.path,
                projectPath: item.projectPath,
                server: machine(of: id)
            )
            // Its agent is ended: brought back, the card holds no place.
            running.status = .done
            let ended = running
            change(id) { $0.kind = .started(ended) }
        }
        let queuePlace = queue.firstIndex(of: id)
        if let queuePlace { queue.remove(at: queuePlace) }
        let deletion = InboxDeletion(
            item: id,
            title: item.title,
            list: item.archivedAt == nil ? .inbox : .archive,
            wasSelected: selection.ids.contains(id),
            queuePlace: queuePlace
        )
        trashedMachines[id] = machine(of: id)
        removeHere(id)
        trashedItems[id] = .some(nil)
        afterWrites(on: target) { [weak self] inbox in
            do throws(AutomationStoreError) {
                let trashed = try await inbox.trash(id)
                guard let trashed else {
                    self?.trashedItems[id] = nil
                    return
                }
                self?.trashedItems[id] = trashed
            } catch {
                // The file stays, and the next read lists it again.
                self?.trashedItems[id] = nil
                Self.log.error("An Inbox item was not deleted", error: error)
            }
        }
        return deletion
    }

    /// Undo of ``delete(_:confirmed:)``: the file is back from the Trash, the item where it was, a task in the queue.
    ///
    /// - Parameter deletion: What the Delete said.
    /// - Throws: `InboxActionError.refused` when the Trash no longer holds the file.
    package func undoDelete(_ deletion: InboxDeletion) async throws(InboxActionError) {
        try await bringBack(deletion, showingIn: deletion.wasSelected ? deletion.list : nil)
    }

    /// Brings a deleted item's file back from the Trash, and the item where it was.
    ///
    /// - Parameters:
    ///   - deletion: What the Delete said.
    ///   - list: The list to show it selected in; `nil` keeps the selection.
    /// - Throws: `InboxActionError.refused` when the Trash no longer holds the file.
    func bringBack(_ deletion: InboxDeletion, showingIn list: InboxView?) async throws(InboxActionError) {
        let id = deletion.item
        let gone = InboxActionError.refused(reason: "The Trash no longer holds “\(deletion.title)”.")
        await writesEnded()
        // Read after await: a server's client may have changed meanwhile, as it connected again.
        let host = trashedMachines[id] ?? nil
        let target = host.map { serverInboxes[$0]?.client.map(HostInbox.init(client:)) } ?? hostInbox
        guard let hostInbox = target else {
            let machine = host == nil ? "The Inbox is not here." : "The item's machine does not answer; try again."
            throw .refused(reason: machine)
        }
        guard case .some(let trashed?) = trashedItems[id] else { throw gone }
        trashedItems[id] = nil
        expectBack(id)
        do throws(AutomationStoreError) {
            try await hostInbox.restore(id, from: trashed)
        } catch {
            // Still in the Trash of its machine, as far as this Mac knows: Undo may try again.
            if host != nil { trashedItems[id] = .some(trashed) }
            throw gone
        }
        guard let restored = await hostInbox.item(id) else { throw gone }
        trashedMachines[id] = nil
        // Re-check after await: a read may have listed it already.
        if let host { putBack(restored, on: host) }
        putBack(restored, showingIn: list)
        if let place = deletion.queuePlace, !queue.contains(id), case .started(let task)? = item(id)?.kind,
            task.status == .queued
        {
            queue.insert(id, at: min(place, queue.count))
        }
        pumpQueue()
    }

    /// True while the Undo of a Delete has something to bring back.
    func canUndoDelete(_ deletion: InboxDeletion) -> Bool {
        trashedItems[deletion.item] != nil
    }

    /// The start of a task deleted on its way is over: its agent, if a workspace came, is ended once it is there.
    ///
    /// - Parameters:
    ///   - id: The deleted item.
    ///   - workspace: The workspace made for it, `nil` when none was.
    ///   - root: The project it was made in, `nil` with no workspace.
    func endDeleted(_ id: UUID, startedIn workspace: WorkspaceModel?, root: String?) {
        if let workspace {
            endingTasks[id]?.path = workspace.path.path(percentEncoded: false)
            endingTasks[id]?.projectPath = root
        } else {
            endingTasks[id] = nil
        }
        endDeletedTasks()
        pumpQueue()
    }

    /// Ends the agents of deleted tasks once they are there, and forgets the start of those that have not come: after
    /// a setup that waits for Allow or failed; each frees its place as it goes.
    func endDeletedTasks() {
        guard let app else { return }
        for (id, ending) in endingTasks {
            // Its workspace is still being made: its start ends it.
            guard let path = ending.path else { continue }
            let project = ending.projectPath.flatMap { root in
                guard let server = ending.server else {
                    return app.windowsOfInbox.projectOrMemberOfInbox(
                        at: URL(filePath: root, directoryHint: .isDirectory)
                    )
                }
                return app.placeOfInbox(at: root, on: server)
            }
            guard let project, !project.isClosed,
                let workspace = project.workspace(at: URL(filePath: path, directoryHint: .isDirectory))
            else {
                // Nothing runs there any more.
                endingTasks[id] = nil
                continue
            }
            if let tab = project.agentTab(of: workspace), let agent = tab.agentPane {
                endingTasks[id] = nil
                // Only the agent stops: terminals the user split beside it stay, as when its pane is closed.
                if tab.orderedPanes.count > 1 {
                    project.tabsOfInbox.removePane(agent, from: tab)
                } else {
                    project.tabsOfInbox.close(tab, answer: .stop, canReopen: false)
                }
            } else {
                // A setup that waits for Allow, or failed: nothing that comes later may start the agent of a deleted task.
                project.creationsOfInbox.forgetAgentStart(at: workspace.path)
                if !project.agentComesLater(in: workspace) { endingTasks[id] = nil }
            }
        }
    }
}

extension InboxProject {
    /// True while the agent of a new workspace waits to start, as after its setup.
    fileprivate func agentComesLater(in workspace: WorkspaceModel) -> Bool {
        guard creationsOfInbox.agentStage(of: workspace) == .agentStarted else { return false }
        let hasTask = creationsOfInbox.agentTasks[PathKey.normalized(workspace.path)] != nil
        return hasTask || setupsOfInbox.runningSetup(at: workspace.path) != nil
    }
}
