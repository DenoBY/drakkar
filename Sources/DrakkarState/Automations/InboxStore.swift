import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// How the `Continue in terminal` session of an item is getting on.
package enum InboxSessionState: Sendable, Hashable {
    case noSession
    /// It waits at its prompt: ending it interrupts nothing.
    case idle
    case busy
    /// Its agent waits for the user's answer, such as a permission.
    case needsYou
}

/// The `Continue in terminal` sessions, which live in the Inbox's own panes.
package protocol InboxSessions: AnyObject {
    /// How the session of the item is getting on.
    func state(ofItem id: UUID) -> InboxSessionState
    /// Ends the session of the item.
    func end(ofItem id: UUID)
}

/// Which list the Inbox shows.
package enum InboxView: Sendable, Hashable {
    case inbox
    case archive
}

/// The chip of the Inbox: which projects' items it lists.
package enum InboxFilter: Sendable, Hashable {
    case any
    /// Items of the project at this root.
    case project(String)
    /// Items of automations without a project.
    case noProject
}

/// One line of the chip's menu.
package struct InboxFilterChoice: Sendable, Hashable {
    package var filter: InboxFilter
    package var title: String
    /// How many items of the list it shows.
    package var count: Int
}

/// A project in the menu of an item without one.
package struct InboxProjectChoice: Sendable, Hashable {
    /// What the row says on its right; the suggestion comes first when both apply.
    package enum Note: String, Sendable, Hashable {
        case suggested
        case folder
    }

    package var project: Project
    package var note: Note?

    package init(project: Project, note: Note?) {
        self.project = project
        self.note = note
    }
}

/// The mark on the rail's button: the most important state, error > needs you > working > done.
package struct InboxRailDot: Sendable, Hashable {
    package enum Status: Sendable, Hashable {
        case error
        case needsYou
        case working
        case done
    }

    package var status: Status
    /// The ring of what the user has not looked at yet.
    package var isUnseen: Bool
}

/// Why an agent can't go on from an item, and where that leads.
package struct InboxResumeBlock: Sendable, Hashable {
    /// The reason, in words for the person.
    package var reason: String
    /// The automation that waits for Allow, which ``InboxStore/showAllow(of:)`` opens; `nil` when Allow wouldn't help.
    package var awaitsAllowOf: UUID?

    package init(reason: String, awaitsAllowOf: UUID? = nil) {
        self.reason = reason
        self.awaitsAllowOf = awaitsAllowOf
    }
}

/// How an answer or a `Run again` went.
package enum InboxActionOutcome: Sendable, Hashable {
    /// It went on its way.
    case sent
    /// No agent started, for this reason.
    case blocked(InboxResumeBlock)
}

/// What `Continue in terminal` starts the session with.
package struct InboxContinuation: Sendable, Hashable {
    package var itemID: UUID
    package var sessionID: String
    package var automation: Automation
    /// The automation's folder, where the session began, on its machine.
    package var folder: URL
    /// The server the session goes on on, `nil` for this Mac: its host starts the agent with what the run had there.
    package var server: HostID?
}

/// What `Continue in terminal` said.
package enum InboxContinueOutcome: Sendable, Hashable {
    case ready(InboxContinuation)
    /// No agent starts, for this reason.
    case blocked(InboxResumeBlock)
}

/// How `Archive` went.
package enum InboxArchiveOutcome: Sendable, Hashable {
    case archived
    /// The session's agent is working: the UI asks, and calls again with `confirmed`.
    case asksFirst
}

/// Where `Start agent` runs the agent of a point.
package enum InboxStartPlace: Sendable, Hashable {
    /// A new workspace of its own.
    case newWorkspace
    /// A new tab of the main checkout.
    case mainCheckout
}

/// A point of a report's plan.
package struct InboxPointRef: Sendable, Hashable {
    package var item: UUID
    package var point: Int

    package init(item: UUID, point: Int) {
        self.item = item
        self.point = point
    }
}

/// Why taking a point of a plan did nothing.
package enum InboxActionError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    case noSuchPoint
    /// The item has no project: the menu asks for one.
    case needsProject
    case refused(reason: String)

    package var description: String {
        switch self {
        case .noSuchPoint: "That point of the plan is no longer there."
        case .needsProject: "Choose a project first."
        case .refused(let reason): reason
        }
    }
}

/// The results in the Inbox: what the program wrote, what the user did with it, and the tasks automations started.
///
/// `inbox/` is the truth; every change goes to its file under the folder's lock, and shows here at once.
/// Without ``AutomationServices`` it stays empty.
@Observable
package final class InboxStore {
    /// The Tasks at once of an automation that does not set it; ``taskLimit(of:)`` is an automation's own.
    package static let taskLimit = Automation.defaultTasksAtOnce
    /// How long after it was made a click on a banner still counts, or a `Run again` still waits for its run.
    private static let showRequestLifetime: TimeInterval = 300

    /// Every item of every machine, newest first: each machine's in its own order, the machines' by time.
    package internal(set) var items: [InboxItem] = []
    /// The server of each item from one, by item; this Mac's items have none.
    package internal(set) var itemMachines: [UUID: HostID] = [:]
    /// The servers whose host answers and whose Inbox was not read yet this run: the list says their items load.
    package internal(set) var loadingServers: Set<HostID> = []
    /// The servers' Inboxes, by host id.
    @ObservationIgnored var serverInboxes: [HostID: ServerInbox] = [:]
    /// True once the folder is read.
    package private(set) var isLoaded = false
    /// The rows selected in the list.
    package internal(set) var selection = InboxSelection(single: nil)
    /// The item the screen shows while one is selected, and the row the arrows move from; setting it leaves it alone
    /// selected.
    package internal(set) var selectedID: UUID? {
        get { selection.lead }
        set { selection = InboxSelection(single: newValue) }
    }
    /// Which list the screen shows.
    package private(set) var view = InboxView.inbox
    /// Which projects' items the list shows.
    package private(set) var filter = InboxFilter.any
    /// True while the screen is open; the UI keeps it current through ``screenOpened()`` and ``screenClosed()``.
    package private(set) var isScreenOpen = false
    /// What another part of the app wants the screen to show; the UI opens it and calls ``showHandled()``.
    package private(set) var itemToShow: UUID?
    /// The answers sent that the program has not taken up yet, by item.
    package internal(set) var pendingAnswers: [UUID: String] = [:]
    /// The points on their way to an agent or the backlog, whose buttons take no second click.
    package internal(set) var pointsBeingTaken: Set<InboxPointRef> = []
    /// The failed items whose `Run again` was asked for, whose cards say a new item comes when the run ends.
    package var rerunning: Set<UUID> {
        Set(rerunAsked.keys)
    }
    /// When each `Run again` was asked for; a run of it seen under way goes in ``rerunRuns``.
    private var rerunAsked: [UUID: Date] = [:]
    /// The run each `Run again` started, by the failed item: the first item of that run takes the failure's place.
    @ObservationIgnored private var rerunRuns: [UUID: UUID] = [:]

    /// The sessions of `Continue in terminal`; `nil` counts as none.
    @ObservationIgnored package weak var sessions: (any InboxSessions)?

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored let services: AutomationServices?
    @ObservationIgnored private let watcher: any FileWatcher
    @ObservationIgnored private let createFolder: @Sendable (URL) throws -> Void
    @ObservationIgnored private var watching: [Task<Void, Never>] = []
    @ObservationIgnored private var known: Set<UUID> = []
    @ObservationIgnored private var reads = 0
    /// The last read that shows: an older one landing later gives way to it.
    @ObservationIgnored private var appliedRead = 0
    /// Counts the changes made here: a read that started before one is older than what shows.
    @ObservationIgnored private(set) var localChanges = 0
    /// Changes on their way to their files, which a read would miss.
    @ObservationIgnored private var writesUnderWay = 0
    /// The last of them: each waits for the one before, so the file ends as what shows here.
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var isTakingRequests = false
    @ObservationIgnored private var takeAgain = false
    /// The tasks waiting for a free place, oldest first, by item.
    @ObservationIgnored var queue: [UUID] = []
    /// The Tasks at once of each automation's version last seen allowed, for while a later one waits for Allow.
    @ObservationIgnored var allowedTaskLimits: [UUID: Int] = [:]
    /// Deleted tasks whose agent is still to be ended, by item: each keeps its place until then.
    @ObservationIgnored var endingTasks: [UUID: EndingTask] = [:]
    /// Deleted items that Undo can bring back, by item: where the Trash holds each, `nil` while it goes there.
    @ObservationIgnored var trashedItems: [UUID: String?] = [:]
    /// The server of each deleted item from one, by item, whose Undo goes there.
    @ObservationIgnored var trashedMachines: [UUID: HostID?] = [:]
    @ObservationIgnored var followScheduled = false
    /// Events of workspaces that came before the items were read.
    @ObservationIgnored var waitingEvents: [BacklogEvent] = []

    static let log = DrakkarLog(.automations)

    /// Creates the store; nothing is read until ``start()``.
    init(
        services: AutomationServices?,
        watcher: any FileWatcher,
        createFolder: @escaping @Sendable (URL) throws -> Void
    ) {
        self.services = services
        self.watcher = watcher
        self.createFolder = createFolder
    }

    /// The Inbox on this Mac's host; `nil` without automations.
    var hostInbox: HostInbox? {
        services?.inbox
    }

    /// Drakkar's Application Support folder, where the background program's files are; `nil` without automations.
    package var supportFolder: AppSupportFolder? {
        services?.folder
    }

    // MARK: - Start and stop

    /// Reads the items and the requests left for the app, and starts following both.
    func start() async {
        guard let services, watching.isEmpty else { return }
        await reload()
        await reconcileTakenPoints()
        await restorePendingAnswers(services)
        failTasksLeftBehind()
        startWatching(services)
        await takeRequests()
        followStartedTasks()
        await followTakenPoints()
    }

    /// Shows as sent what waits for the program to take it: an answer that waits for its run outlives the app.
    private func restorePendingAnswers(_ services: AutomationServices) async {
        let waiting = await services.host.pendingRequests() ?? []
        for request in waiting {
            guard case .answer(let id, let label) = request.action, pendingAnswers[id] == nil,
                case .question(let options, nil)? = item(id)?.kind, options.contains(where: { $0.label == label })
            else { continue }
            pendingAnswers[id] = label
        }
    }

    /// Stops following the files.
    func stop() {
        watching.forEach { $0.cancel() }
        watching = []
        stopServers()
    }

    private func startWatching(_ services: AutomationServices) {
        let itemChanges = services.inbox.changes()
        watching.append(
            Task { [weak self] in
                for await _ in itemChanges { await self?.reload() }
            }
        )
        let requestChanges = services.host.requestChanges()
        watching.append(
            Task { [weak self] in
                for await _ in requestChanges { await self?.takeRequests() }
            }
        )
    }

    /// The app's minute: what no event tells, such as a workspace that went away.
    func tick() async {
        await reload()
        await reconcileTakenPoints()
        await takeRequests()
        for host in serverInboxes.keys { await takeServerRequests(host) }
        followStartedTasks()
        await followTakenPoints()
    }

    /// Reads the folder again and tells of what is new.
    package func reload() async {
        guard let hostInbox else { return }
        await writesEnded()
        reads += 1
        let current = reads
        let changes = localChanges
        // A host that did not answer changes nothing here.
        guard let all = await hostInbox.all() else { return }
        let read = all.sorted(by: InboxStore.isNewer)
        // Re-check after await. Only an older read gives way: whoever awaits this one acts on the items right after,
        // so it must show what it read even while a newer read, such as the watcher's, is still under way.
        guard current > appliedRead else { return }
        // A change made meanwhile may not be in this read.
        guard changes == localChanges else {
            await reload()
            return
        }
        appliedRead = current
        let isFirst = !isLoaded
        let newItems = read.filter { !known.contains($0.id) }
        known = Set(read.map(\.id))
        let merged = mergedWithServers(read)
        if merged != items { items = merged }
        isLoaded = true
        replaceRerunFailures()
        if isFirst { applyWaitingEvents() }
        noteAutomationsChanged()
        if !isFirst { newItems.forEach(tellOf) }
        pickVisible()
    }

    nonisolated static func isNewer(_ first: InboxItem, than second: InboxItem) -> Bool {
        first.createdAt == second.createdAt
            ? first.id.uuidString < second.id.uuidString
            : first.createdAt > second.createdAt
    }

    /// Tells of an item that came while the app is open; with the app closed the program posts a banner instead.
    func tellOf(_ item: InboxItem) {
        guard item.archivedAt == nil, let app else { return }
        var category = NoticeCategory.finished
        var tone = NoticeMessage.Tone.done
        var detail = item.title
        switch item.kind {
        case .question:
            category = .needsYou
            tone = .waiting
        case .failure(let reason, _, _):
            tone = .error
            detail = reason
        case .report, .digest:
            break
        case .started:
            // The app wrote it and tells when the workspace is there.
            return
        }
        app.noticeCenter.post(
            .automation(.inboxItem(item: item.id, automation: item.automationName, title: detail, tone: tone)),
            category: category,
            in: app.appNoticeWindow,
            seen: isScreenOpen
        )
    }

    // MARK: - Reading

    /// The item `id`.
    package func item(_ id: UUID) -> InboxItem? {
        items.first { $0.id == id }
    }

    /// The record of what a run came to: its report or digest, the newest when there are several, archived or not.
    package func result(ofRun run: UUID) -> InboxItem? {
        items.first { item in
            guard item.runID == run else { return false }
            switch item.kind {
            case .report, .digest: return true
            case .question, .failure, .started: return false
            }
        }
    }

    /// The item the screen shows.
    package var selectedItem: InboxItem? {
        selectedID.flatMap(item)
    }

    private func isIn(_ list: InboxView, _ item: InboxItem) -> Bool {
        (item.archivedAt != nil) == (list == .archive)
    }

    private func matchesFilter(_ item: InboxItem) -> Bool {
        switch filter {
        case .any: true
        case .project(let root): item.projectPath == root
        case .noProject: item.projectPath == nil
        }
    }

    /// The list the screen shows, newest first.
    package var visibleItems: [InboxItem] {
        items.filter { isIn(view, $0) && matchesFilter($0) }
    }

    /// The number of items that ask something of the user, for the Inbox's segment.
    package var askingCount: Int {
        items.lazy.filter { self.isAsking($0) }.count
    }

    /// True when `item` still asks something of the user: it is unread, or it waits for them though read.
    ///
    /// The rail's mark, the segment's number and the rows go by it, so what was seen and asks nothing goes quiet.
    package func isAsking(_ item: InboxItem) -> Bool {
        item.archivedAt == nil && (!item.isSeen || waitsForUser(item))
    }

    /// True when `item` waits for the user whether read or not: an unanswered question, a task or a session that
    /// needs them.
    private func waitsForUser(_ item: InboxItem) -> Bool {
        if sessions?.state(ofItem: item.id) == .needsYou { return true }
        switch item.kind {
        case .question(_, nil): return pendingAnswers[item.id] == nil
        case .started(let task): return task.status == .needsYou
        default: return false
        }
    }

    /// The name of the project at `path`: what Welcome lists, else the folder's name.
    package func projectName(atPath path: String) -> String {
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let key = PathKey.normalized(root)
        return app?.knownProjects.all.first { PathKey.normalized($0.root) == key }?.name ?? root.lastPathComponent
    }

    /// True when the chip shows: with one source and no item without a project there is nothing to choose.
    package var showsFilter: Bool {
        if filter != .any { return true }
        let sources = Set(items.filter { isIn(view, $0) }.map(\.projectPath))
        return sources.count > 1 || sources.contains(nil)
    }

    /// The chip's menu: `Any`, the projects with their numbers, `No project` last.
    package var filterChoices: [InboxFilterChoice] {
        let inView = items.filter { isIn(view, $0) }
        var choices = [InboxFilterChoice(filter: .any, title: "Any", count: inView.count)]
        let roots = Set(inView.compactMap(\.projectPath)).sorted { projectName(atPath: $0) < projectName(atPath: $1) }
        for root in roots {
            let count = inView.filter { $0.projectPath == root }.count
            choices.append(InboxFilterChoice(filter: .project(root), title: projectName(atPath: root), count: count))
        }
        let without = inView.filter { $0.projectPath == nil }.count
        choices.append(InboxFilterChoice(filter: .noProject, title: "No project", count: without))
        return choices
    }

    /// The projects the menu of an item without a project offers.
    package var projectChoices: [Project] {
        app?.knownProjects.all ?? []
    }

    /// Returns what that menu shows for a point of a plan: ``projectChoices``, in their order, with their notes.
    ///
    /// - Parameter point: The point.
    /// - Returns: The choices; none of them is picked, the suggested one included.
    package func projectChoices(for point: InboxPlanPoint) async -> [InboxProjectChoice] {
        var choices: [InboxProjectChoice] = []
        for project in projectChoices {
            var note: InboxProjectChoice.Note?
            if project.name.caseInsensitiveCompare(point.suggestedProject ?? "") == .orderedSame {
                note = .suggested
            } else if let files = app?.services.files, await !files.nestedRepositories(in: project.root).isEmpty {
                note = .folder
            }
            choices.append(InboxProjectChoice(project: project, note: note))
        }
        return choices
    }

    /// The tasks a run started, for its report and its row in Runs.
    package func tasks(startedBy run: UUID) -> [InboxStartedTask] {
        items.compactMap { item in
            guard item.taskRequest?.runID == run, case .started(let task) = item.kind else { return nil }
            return task
        }
    }

    /// The mark on the rail's button, `nil` when there is nothing to tell.
    ///
    /// The UI shows it while the screen is closed.
    package var railDot: InboxRailDot? {
        let live = items.filter { $0.archivedAt == nil }
        // A failure read asks nothing more until it fails again, and that one comes unread.
        let failedUnread = live.contains { item in
            if case .failure = item.kind { return !item.isSeen && !rerunning.contains(item.id) }
            return false
        }
        if failedUnread { return InboxRailDot(status: .error, isUnseen: true) }
        let waiting = live.filter { waitsForUser($0) }
        if !waiting.isEmpty { return InboxRailDot(status: .needsYou, isUnseen: waiting.contains { !$0.isSeen }) }
        let sessionBusy = live.contains { sessions?.state(ofItem: $0.id) == .busy }
        let startedWork = live.contains { item in
            if case .started(let task) = item.kind { return task.status == .working }
            return false
        }
        // A run alone leaves no mark: it has no record here yet, so the Inbox would show nothing of it. A failure
        // run again has one, and its card says it runs.
        let rerunsLive = live.contains { rerunning.contains($0.id) }
        if sessionBusy || startedWork || rerunsLive {
            return InboxRailDot(status: .working, isUnseen: false)
        }
        // A result read asks nothing more of the user, so only an unread one marks the button.
        let hasUnread = live.contains { item in
            switch item.kind {
            case .report, .digest: !item.isSeen
            default: false
            }
        }
        return hasUnread ? InboxRailDot(status: .done, isUnseen: true) : nil
    }

    /// Why an agent can't go on from `item` as things are now, for the card; the actions read the disk again.
    package func resumeBlock(of item: InboxItem) -> InboxResumeBlock? {
        guard let entry = app?.automations.entry(id: item.automationID) else { return nil }
        guard entry.allowRequest != nil else { return nil }
        return Self.waitsBlock(name: entry.displayName, id: item.automationID)
    }

    private static func waitsBlock(name: String, id: UUID) -> InboxResumeBlock {
        InboxResumeBlock(reason: "\(name) changed and waits for Allow, so its agent can't go on.", awaitsAllowOf: id)
    }

    // MARK: - The screen

    /// The screen opened: what it selects counts as read.
    package func screenOpened() {
        isScreenOpen = true
        pickVisible()
    }

    /// The screen closed; a session in it goes on.
    package func screenClosed() {
        isScreenOpen = false
    }

    /// Shows the Inbox or the Archive.
    package func setView(_ newView: InboxView) {
        view = newView
        pickVisible()
    }

    /// Lists the items of `newFilter`.
    package func setFilter(_ newFilter: InboxFilter) {
        filter = newFilter
        pickVisible()
    }

    /// Keeps the selection in the list, or moves it to the top: what the open screen shows counts as read.
    ///
    /// A failure whose `Run again` item is still to come keeps the selection, for that item to take it over.
    func pickVisible() {
        guard isScreenOpen else { return }
        let list = visibleItems
        let awaitsRerun = selectedID.map { rerunRuns[$0] != nil } ?? false
        if !awaitsRerun, !list.contains(where: { $0.id == selectedID }) {
            selectedID = list.first?.id
        } else if selection.isSeveral {
            let shown = selection.ids.intersection(list.map(\.id))
            if shown != selection.ids { selection.ids = shown.union(selectedID.map { [$0] } ?? []) }
        }
        markSeenIfAlone()
    }

    /// Marks the selected item as looked at when it is the only one: several show none of their cards.
    func markSeenIfAlone() {
        if !selection.isSeveral, let selectedID { markSeen(selectedID) }
    }

    /// Selects a row alone; a digest that was read leaves for Archive as the selection moves on, with Undo, when it
    /// was selected alone: one of several stays.
    ///
    /// - Parameter id: The item.
    package func select(_ id: UUID?) {
        let previous = selection.isSeveral ? nil : selectedItem
        selectedID = id
        if let id { markSeen(id) }
        if let previous, previous.id != id, case .digest = previous.kind, previous.archivedAt == nil,
            (sessions?.state(ofItem: previous.id) ?? .noSession) == .noSession
        {
            moveToArchive(previous, clearsAnswer: false)
        }
    }

    /// Opens the item from a notice or a banner.
    package func show(_ id: UUID) {
        filter = .any
        if let item = item(id) { view = item.archivedAt == nil ? .inbox : .archive }
        selectedID = id
        itemToShow = id
        if isScreenOpen { markSeen(id) }
        // A banner may name an item written a moment ago.
        if item(id) == nil { Task { [weak self] in await self?.reload() } }
    }

    /// Opens the result of a run that ended well, when it has one and the Inbox has somewhere to open.
    ///
    /// - Parameter run: The run.
    /// - Returns: False when nothing opens, and the run's own page is the place to look.
    package func showResult(of run: AutomationRun) async -> Bool {
        guard run.status == .done, result(ofRun: run.id) != nil, await app?.canShowInbox() == true,
            // Re-check after await: the result may have gone meanwhile.
            let result = result(ofRun: run.id)
        else { return false }
        show(result.id)
        return true
    }

    /// The UI opened what ``itemToShow`` asked for.
    package func showHandled() {
        itemToShow = nil
    }

    /// Takes the user to where `block` leads: the automation's Allow.
    package func showAllow(of block: InboxResumeBlock) {
        guard let id = block.awaitsAllowOf else { return }
        app?.automations.show(id, page: .general)
    }

    /// Takes the user to the Tools of the item's automation, from `Agent wasn't allowed to use …`.
    package func showTools(of item: InboxItem) {
        app?.automations.show(item.automationID, page: .tools)
    }

    /// Returns true when the automation's Tools have something to turn on for `reason`.
    package func canTurnOn(_ reason: InboxReasonRow) -> Bool {
        reason.hasToolsRow || app?.connections.entry(named: reason.tool) != nil
    }

    /// Marks an item as looked at.
    package func markSeen(_ id: UUID) {
        guard let item = item(id), !item.isSeen else { return }
        change(id) { $0.isSeen = true }
    }

    // MARK: - Changing an item

    /// Changes an item here at once and in its file, under the folder's lock.
    func change(_ id: UUID, _ edit: @escaping @Sendable (inout InboxItem) -> Void) {
        // A server that does not answer takes no change: its item stays as it was read.
        guard let index = items.firstIndex(where: { $0.id == id }), let target = inbox(of: id) else { return }
        edit(&items[index])
        changeServerCopy(id, edit)
        afterWrites(on: target) { inbox in
            do throws(AutomationStoreError) {
                try await inbox.update(id, edit)
            } catch {
                Self.log.error("An Inbox item was not saved", error: error)
            }
        }
    }

    /// Runs `write` on the files once the writes before it are done: a change made here, which a read would miss.
    ///
    /// - Parameters:
    ///   - target: The Inbox of the item's machine; this Mac's when `nil`.
    ///   - write: The write.
    func afterWrites(on target: HostInbox? = nil, _ write: @escaping (HostInbox) async -> Void) {
        guard let inbox = target ?? hostInbox else { return }
        localChanges += 1
        writesUnderWay += 1
        let previous = lastWrite
        lastWrite = Task { [weak self] in
            await previous?.value
            await write(inbox)
            self?.writesUnderWay -= 1
        }
    }

    /// Takes an item out of the list here, as Delete does; its file is the caller's.
    func removeHere(_ id: UUID) {
        localChanges += 1
        removeServerCopy(id)
        items.removeAll { $0.id == id }
        rerunAsked[id] = nil
        rerunRuns[id] = nil
    }

    /// Puts an item whose file came back into the list, unless a read listed it already, and shows it when asked.
    ///
    /// - Parameters:
    ///   - item: The item, as its file has it.
    ///   - list: The list to show it selected in; `nil` keeps the selection.
    func putBack(_ item: InboxItem, showingIn list: InboxView?) {
        localChanges += 1
        known.insert(item.id)
        if self.item(item.id) == nil {
            items.insert(item, at: items.firstIndex { Self.isNewer(item, than: $0) } ?? items.endIndex)
        }
        guard let list else { return }
        view = list
        selectedID = item.id
    }

    /// Notes that the file of `id` comes back: a read that finds it then tells of no new item.
    func expectBack(_ id: UUID) {
        known.insert(id)
    }

    /// Waits until what shows here is in the files.
    package func writesEnded() async {
        while writesUnderWay > 0, let lastWrite { await lastWrite.value }
    }

    /// Adds an item here and writes its file on its machine.
    ///
    /// - Parameters:
    ///   - item: The item.
    ///   - server: The server whose Inbox holds it, `nil` for this Mac's; one that does not answer takes nothing.
    func add(_ item: InboxItem, on server: HostID? = nil) {
        var target: HostInbox?
        if let server {
            guard let client = client(ofServer: server) else { return }
            target = HostInbox(client: client)
            putBack(item, on: server)
        } else {
            guard hostInbox != nil else { return }
        }
        known.insert(item.id)
        items.insert(item, at: items.firstIndex { Self.isNewer(item, than: $0) } ?? items.endIndex)
        afterWrites(on: target) { inbox in
            do throws(AutomationStoreError) {
                try await inbox.write(item)
            } catch {
                Self.log.error("An Inbox item was not written", error: error)
            }
        }
    }

    // MARK: - Archive

    /// `Archive`: a session that works asks first; one at its prompt ends quietly.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - confirmed: The user said to stop the working session.
    /// - Returns: Whether it went, or the UI has to ask.
    @discardableResult
    package func archive(_ id: UUID, confirmed: Bool = false) -> InboxArchiveOutcome {
        guard let item = item(id), !isOffline(id) else { return .archived }
        if archiveStopsAgent(id), !confirmed { return .asksFirst }
        if (sessions?.state(ofItem: id) ?? .noSession) != .noSession { sessions?.end(ofItem: id) }
        moveToArchive(item, clearsAnswer: false)
        return .archived
    }

    /// True when Archive of `id` stops the agent of its session, which asks the user first.
    package func archiveStopsAgent(_ id: UUID) -> Bool {
        let state = sessions?.state(ofItem: id) ?? .noSession
        return state == .busy || state == .needsYou
    }

    /// `Not a task`: the question goes to Archive with no agent told; Undo opens it again.
    package func notATask(_ id: UUID) {
        guard let item = item(id), case .question(let options, nil) = item.kind else { return }
        change(id) { $0.kind = .question(options: options, answer: Self.notATaskLabel) }
        moveToArchive(item, clearsAnswer: true)
    }

    /// The answer ``notATask(_:)`` leaves on the question.
    package nonisolated static let notATaskLabel = "Not a task"

    private func moveToArchive(_ item: InboxItem, clearsAnswer: Bool) {
        markArchived(item.id)
        pickVisible()
        tell(.archived(item: item.id, title: item.title, clearsAnswer: clearsAnswer))
    }

    /// Moves an item to Archive here and in its file, with no notice and the selection as it was.
    func markArchived(_ id: UUID) {
        let moment = services?.now() ?? Date()
        change(id) { $0.archivedAt = moment }
        // Archived by hand, the failure no longer waits for its Run again item to take the selection over.
        rerunRuns[id] = nil
    }

    /// Undo of Archive: the item is back where it was and selected.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - clearsAnswer: The question opens again, as `Not a task` closed it.
    package func undoArchive(_ id: UUID, clearsAnswer: Bool = false) {
        guard let item = item(id), item.archivedAt != nil else { return }
        change(id) { stored in
            stored.archivedAt = nil
            if clearsAnswer, case .question(let options, _) = stored.kind {
                stored.kind = .question(options: options, answer: nil)
            }
        }
        view = .inbox
        selectedID = id
    }

    /// `Restore to Inbox`, from the Archive.
    package func restore(_ id: UUID) {
        undoArchive(id)
    }

    /// True while the Undo of Archive has something to bring back.
    func canUndoArchive(_ id: UUID) -> Bool {
        item(id)?.archivedAt != nil
    }

    // MARK: - Going on from an item

    /// Answers a question: the agent goes on in the background, unless the automation changed.
    ///
    /// While the run that asked still goes, the answer waits for it and goes on when it ends.
    ///
    /// - Parameters:
    ///   - id: The question's item.
    ///   - label: The label picked.
    /// - Returns: `.blocked` with the reason when no agent starts; the question stays open.
    package func answer(_ id: UUID, label: String) async -> InboxActionOutcome {
        guard let services, let item = item(id), case .question(let options, nil) = item.kind,
            options.contains(where: { $0.label == label }), pendingAnswers[id] == nil
        else {
            return .blocked(InboxResumeBlock(reason: "This question can't be answered any more."))
        }
        if let host = itemMachines[id] { return await answer(id, label: label, on: host) }
        switch await resumeCheck(of: item, store: services.store, host: services.host) {
        case .failure(let block):
            await app?.automations.refresh()
            return .blocked(block)
        case .success:
            break
        }
        // Re-check after await: a second click may have sent it.
        guard pendingAnswers[id] == nil else { return .sent }
        pendingAnswers[id] = label
        do throws(AutomationStoreError) {
            _ = try await services.host.request(.answer(itemID: id, label: label))
        } catch {
            pendingAnswers[id] = nil
            return .blocked(InboxResumeBlock(reason: "Your answer did not reach the agent: \(ErrorText.of(error))"))
        }
        await services.background.wakeProgram()
        return .sent
    }

    /// `Continue in terminal`: says what the session starts with, unless the automation changed or an agent has it.
    ///
    /// - Parameter id: The item.
    /// - Returns: `.blocked` with the reason when no agent may start.
    package func continueInTerminal(_ id: UUID) async -> InboxContinueOutcome {
        guard let services, let item = item(id) else {
            return .blocked(InboxResumeBlock(reason: "This item is gone."))
        }
        guard let machine = machine(ofItem: id, services) else { return .blocked(Self.offlineBlock) }
        switch await resumeCheck(of: item, store: machine.store, host: machine.host) {
        case .failure(let block):
            await app?.reloadAutomations(on: machine.server)
            return .blocked(block)
        case .success(let ready):
            if ready.session.hasWaitingAnswer {
                // A copy on its way out left it for the next one, and with no schedule nothing else starts one; a
                // server's daemon takes it itself.
                if machine.server == nil { await services.background.startProgram() }
                return .blocked(
                    InboxResumeBlock(reason: "Your answer is on its way to the agent, so it can't go on in a terminal.")
                )
            }
            guard !ready.session.isInUse, let session = ready.session.id else {
                let name = ready.automation.name
                return .blocked(
                    InboxResumeBlock(reason: "\(name) is still running, so its agent can't go on in a terminal yet.")
                )
            }
            return .ready(
                InboxContinuation(
                    itemID: id,
                    sessionID: session,
                    automation: ready.automation,
                    folder: ready.folder,
                    server: machine.server
                )
            )
        }
    }

    /// What the program's files say of the session behind an item.
    private struct ResumeSession: Sendable, Hashable {
        /// `nil` while a run that just began has not told its session yet.
        var id: String?
        /// A run under way holds it.
        var isInUse: Bool
        /// An answer to the item waits for the program.
        var hasWaitingAnswer: Bool
    }

    private struct ReadyResume: Sendable, Hashable {
        var session: ResumeSession
        var automation: Automation
        var folder: URL
    }

    private enum ResumeResult {
        case success(ReadyResume)
        case failure(InboxResumeBlock)
    }

    /// Why nothing goes to the machine of an item that does not answer.
    static let offlineBlock = InboxResumeBlock(reason: "The item's machine does not answer; try again.")

    /// The automations of the machine of item `id`: its server's while it answers, this Mac's for its own items;
    /// `nil` for a server's that does not answer.
    private func machine(ofItem id: UUID, _ services: AutomationServices) -> AutomationHome? {
        automationsOf(itemMachines[id], services)
    }

    /// Checks on the disk of the item's machine, right before anything starts, that the agent of `item` may go on.
    private func resumeCheck(
        of item: InboxItem,
        store: any AutomationStore,
        host: HostAutomations
    ) async -> ResumeResult {
        guard let session = await session(of: item, host) else {
            let reason = "Drakkar couldn't read the state of \(item.automationName)'s run."
            return .failure(InboxResumeBlock(reason: reason))
        }
        guard session.id != nil || session.isInUse else {
            return .failure(InboxResumeBlock(reason: "This run left no session to go on with."))
        }
        guard let entry = await store.list().first(where: { $0.automation?.id == item.automationID }) else {
            return .failure(InboxResumeBlock(reason: "\(item.automationName) is gone."))
        }
        switch await store.check(item.automationID, inFolder: entry.slug) {
        case .ready(let automation, let folder, _):
            return .success(ReadyResume(session: session, automation: automation, folder: folder))
        case .waitsForAllow:
            return .failure(Self.waitsBlock(name: entry.displayName, id: item.automationID))
        case .refused(let reason):
            return .failure(InboxResumeBlock(reason: reason))
        }
    }

    /// What the host says of the session; `nil` when it did not answer, which lets nothing go on.
    private func session(of item: InboxItem, _ host: HostAutomations) async -> ResumeSession? {
        let itemID = item.id
        let runID = item.runID
        var session = item.sessionID
        if session == nil, let runID { session = await host.find(runID)?.sessionID }
        guard let pending = await host.pendingRequests(),
            let isInUse = await host.sessionInUse(run: runID, session: session)
        else { return nil }
        let hasAnswer = pending.contains { request in
            if case .answer(itemID, _) = request.action { return true }
            return false
        }
        return ResumeSession(id: session, isInUse: isInUse, hasWaitingAnswer: hasAnswer)
    }

    /// `Run again` of a failure: a task starts anew, a run of the automation goes as `Run now` does.
    ///
    /// - Parameter id: The failed item.
    /// - Returns: `.blocked` with the reason when nothing starts.
    package func runAgain(_ id: UUID) async -> InboxActionOutcome {
        guard let item = item(id), let app else {
            return .blocked(InboxResumeBlock(reason: "This item is gone."))
        }
        if isOffline(id) { return .blocked(Self.offlineBlock) }
        if item.taskRequest != nil { return retryTask(item) }
        do throws(AutomationActionError) {
            try await app.automations.runNow(item.automationID)
            rerunAsked[id] = services?.now() ?? Date()
            return .sent
        } catch {
            if case .waitsForAllow(let name) = error {
                return .blocked(Self.waitsBlock(name: name, id: item.automationID))
            }
            return .blocked(InboxResumeBlock(reason: ErrorText.of(error)))
        }
    }

    // MARK: - Requests the app takes

    /// Reads the requests that are the app's: a task to start, an item to show.
    ///
    /// Each is removed as it is taken, and checked: anything with a shell can write that folder.
    package func takeRequests() async {
        guard let services else { return }
        guard !isTakingRequests else {
            takeAgain = true
            return
        }
        isTakingRequests = true
        defer { isTakingRequests = false }
        repeat {
            takeAgain = false
            let waiting = (await services.host.pendingRequests() ?? []).filter { !$0.action.isForBackgroundProgram }
            for request in waiting {
                // Taken once: a request another look took meanwhile is not done twice.
                guard await services.host.take(request.id) else { continue }
                switch request.action {
                case .startTask(let task):
                    await accept(task)
                case .showItem(let id):
                    if isFresh(request, on: nil) { _ = await showFromBanner(id) }
                default:
                    break
                }
            }
        } while takeAgain
    }

    /// Whether a request to show an item is recent enough to be shown.
    ///
    /// One older than a few minutes is no click the user waits on. A server's is timed by its clock, as far ahead of
    /// this Mac's as its handshake told.
    func isFresh(_ request: AutomationRequest, on server: HostID?) -> Bool {
        let offset = server.flatMap { serverInboxes[$0]?.offset } ?? 0
        let now = (services?.now() ?? Date()).addingTimeInterval(offset)
        return now.timeIntervalSince(request.createdAt) <= Self.showRequestLifetime
    }

    /// Answers a banner the program posted: its `notice` is an item, or for `X changed` an automation; one not
    /// read yet is looked for on the host.
    ///
    /// - Returns: False when `id` names neither.
    func showFromBanner(_ id: UUID) async -> Bool {
        if showKnownFromBanner(id) { return true }
        guard await hostInbox?.item(id) != nil else { return false }
        show(id)
        return true
    }

    /// Answers a banner the program posted, as ``showFromBanner(_:)`` does, at once for what is read already.
    ///
    /// - Returns: False when `id` names nothing read yet.
    func showKnownFromBanner(_ id: UUID) -> Bool {
        if app?.automations.entry(id: id) != nil {
            app?.automations.show(id, page: .general)
            return true
        }
        guard item(id) != nil else { return false }
        show(id)
        return true
    }

    // MARK: - Agents that go on

    /// The program's records changed: a `Run again` is over once its run came and went, or none came for too long.
    func noteRunsChanged() {
        let now = services?.now() ?? Date()
        for (id, asked) in rerunAsked {
            let runs = item(id).flatMap { app?.automations.runningRuns(of: $0.automationID) } ?? []
            if let run = runs.first {
                if rerunRuns[id] == nil { rerunRuns[id] = run.id }
            } else if rerunRuns[id] != nil || now.timeIntervalSince(asked) > Self.showRequestLifetime {
                rerunAsked[id] = nil
            }
        }
        replaceRerunFailures()
    }

    /// Moves each failure a `Run again` answered to Archive, quietly, once its run's item is here: one card per
    /// failing automation, not one per try.
    ///
    /// The program writes the run's record before its items, so the item may come after the run is seen over; a run
    /// that went well archives the failure itself, and then only the selection moves.
    private func replaceRerunFailures() {
        for (failed, run) in rerunRuns {
            guard let old = item(failed) else {
                rerunRuns[failed] = nil
                continue
            }
            guard let fresh = items.first(where: { $0.runID == run && $0.archivedAt == nil }) else {
                // The program archives a failure after the run's items, so one archived with its run over has no
                // item to wait for: a Run first that found nothing leaves none.
                let isUnderWay = app?.automations.runningRuns(of: old.automationID).contains { $0.id == run } ?? true
                if old.archivedAt != nil, !isUnderWay {
                    rerunRuns[failed] = nil
                    rerunAsked[failed] = nil
                    pickVisible()
                }
                continue
            }
            rerunRuns[failed] = nil
            rerunAsked[failed] = nil
            if old.archivedAt == nil {
                let moment = services?.now() ?? Date()
                change(failed) { $0.archivedAt = moment }
            }
            // In Archive the failure stays in the list, and the selection with it.
            if selectedID == failed, view == .inbox { selectedID = fresh.id }
            pickVisible()
        }
    }

    /// An answer sent is over once the program took it up, or the automation changed and the card says why instead;
    /// a new Tasks at once applies at once.
    func noteAutomationsChanged() {
        let still = pendingAnswers.filter { id, _ in
            guard let item = item(id), case .question(_, nil) = item.kind else { return false }
            return resumeBlock(of: item) == nil
        }
        if still != pendingAnswers { pendingAnswers = still }
        rememberTaskLimits()
        pumpQueue()
    }

    /// An agent's status changed, or its pane came or went: the cards of started tasks and the points agents took
    /// follow, once per turn of the main actor.
    ///
    /// Never at once: a pane moving to another tab leaves its tab first, and for that moment it looks closed.
    func noteAgentStatusChanged() {
        guard !followScheduled, services != nil else { return }
        followScheduled = true
        Task { [weak self] in
            self?.followScheduled = false
            self?.followStartedTasks()
            await self?.followTakenPoints()
        }
    }
}
