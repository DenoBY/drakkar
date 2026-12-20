import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the tabs of a project take from the app: the settings of the questions before closing, the save of the
/// layout, and what follows the agents of the tabs that close.
@MainActor
protocol ProjectTabsApp: AnyObject {
    var settings: Settings { get }
    var inbox: InboxStore { get }
    func scheduleSave()
    func visibilityChanged()
    func stopAskingBeforeClosingPane()
    func stopAskingBeforeClosingTab()
    func agentsStopped(_ panes: [PaneModel])
    func forgetNotifications(of tab: TabModel)
    func tellTurn(_ fact: AgentTurnFact, of pane: PaneModel)
    func preferences(for root: URL) -> ProjectPreferences
    func remember(_ entry: ProjectPreferences)
}

extension AppStore: ProjectTabsApp {}

/// What the tabs of a project need from the project: its dialog, its copies and files, the strip of its places, and
/// what goes with a tab that closes.
@MainActor
protocol ProjectTabsDelegate: AnyObject {
    var dialog: ProjectDialog? { get set }
    var files: FilesStore? { get }
    func workspace(at path: URL) -> WorkspaceModel?
    /// The open tabs of every place of the project's tab, with their places' stores.
    var strip: PlaceStrip { get }
    func stripTab(id: UUID) -> PlaceTab?
    /// The tabs of the project's other places in its tab: a close question there may name a tab of this one.
    var otherPlaceTabs: [ProjectTabs] { get }
    /// Shows this place in the project's tab.
    func showThisPlace()
    func markSeen(_ tab: TabModel)
    func forgetMissing(_ copy: WorkspaceModel) async
    /// Drops the delete Review held back for the agent `agentID`, whose pane closed.
    func forgetDeferredDelete(of agentID: String)
    /// Ends the agent of `pane`, whose copy a removal takes.
    func endAgent(in pane: PaneModel)
}

extension ProjectStore: ProjectTabsDelegate {
    func forgetMissing(_ copy: WorkspaceModel) async {
        await worktrees.forgetMissing(copy)
    }

    var otherPlaceTabs: [ProjectTabs] {
        placeGroup.filter { $0 !== self }.map(\.tabState)
    }

    func showThisPlace() {
        tabStore.showPlace(self)
    }

    func forgetDeferredDelete(of agentID: String) {
        review?.forgetDeferredDelete(of: agentID)
    }

    func endAgent(in pane: PaneModel) {
        app?.reviews?.delegate?.endAgent(in: pane, of: self)
    }
}

extension ProjectStore {
    /// See ``ProjectTabs/activate(_:)``.
    package func activate(_ tab: TabModel) {
        tabState.activate(tab)
    }

    /// See ``PanePrograms/restart(_:)``.
    package func restart(_ pane: PaneModel) {
        panePrograms.restart(pane)
    }

    /// See ``PanePrograms/readSessionTitle(of:after:)``.
    func readSessionTitle(of pane: PaneModel, after event: AgentEvent) {
        panePrograms.readSessionTitle(of: pane, after: event)
    }
}

/// The tabs of a project: their opening, closing with the questions before it, order, moves of panes and titles; and
/// what the project keeps about them besides the tabs themselves: the one each copy showed last, the closed ones
/// ⇧⌘T and a removal's Undo open again, the saved ones still to place, and whether they are placed yet.
@MainActor
@Observable
package final class ProjectTabs {
    /// The terminal tab each copy showed last, by the copy's path: a click on its row opens it.
    @ObservationIgnored private var lastShown: [URL: UUID] = [:]
    /// Focus changes so far; stamps ``PaneModel/focusOrder``.
    @ObservationIgnored private var focusCount = 0
    /// Tabs of the main checkout closed this run, the last one last: what ⇧⌘T brings back.
    @ObservationIgnored private var closedMain: [ClosedTab] = []
    /// Tabs of agents that removals closed, by trash batch: what the batch's Undo, or its stop, opens again.
    @ObservationIgnored private(set) var retired: [UUID: [RetiredTab]] = [:]
    /// The saved layout while the project still loads, kept so a save in the meantime does not lose it.
    @ObservationIgnored var layoutToRestore: ProjectLayout?
    /// Saved tabs of copies git did not list when they were restored, such as while git failed or an external disk was
    /// not mounted: they are saved again as they were and open once the copy shows up.
    @ObservationIgnored var unplacedLayouts: [WorkspaceLayout] = []
    /// True from the project's appearing until ``AppStore`` has loaded it and placed its tabs.
    @ObservationIgnored private(set) var isOpening = false
    @ObservationIgnored private var openingWaiters: [CheckedContinuation<Void, Never>] = []
    /// The project whose tabs these are.
    @ObservationIgnored weak var delegate: (any ProjectTabsDelegate)?
    /// The project's copies, tabs and services.
    let model: ProjectModel
    /// The programs of the tabs' panes.
    let programs: PanePrograms
    /// How the window shows the project, which a tab coming forward switches to Workspaces.
    let viewState: ProjectViewState
    /// The agents' copies, which a closed tab may have been all that kept.
    let agentCopies: AgentCopies
    /// The setups of new workspaces, whose agents wait in shells until they ran.
    let setups: WorkspaceSetups
    /// The creations of workspaces, which keep the tasks their agents start with.
    let creations: WorkspaceCreation
    @ObservationIgnored weak let app: (any ProjectTabsApp)?

    init(
        model: ProjectModel,
        programs: PanePrograms,
        viewState: ProjectViewState,
        agentCopies: AgentCopies,
        setups: WorkspaceSetups,
        creations: WorkspaceCreation,
        app: (any ProjectTabsApp)?
    ) {
        self.model = model
        self.programs = programs
        self.viewState = viewState
        self.agentCopies = agentCopies
        self.setups = setups
        self.creations = creations
        self.app = app
    }

    /// The working copy a tab runs in.
    func workspace(of tab: TabModel) -> WorkspaceModel {
        delegate?.workspace(at: tab.workspacePath) ?? model.main
    }

    /// True while saved tabs may still open: the project loads, or a copy they wait for is not listed yet.
    var waitsForSavedTabs: Bool {
        layoutToRestore != nil || !unplacedLayouts.isEmpty
    }

    /// Forgets the saved tabs not placed yet: the project closed while it loaded, and they went back to Welcome.
    func dropSavedTabs() {
        layoutToRestore = nil
        unplacedLayouts = []
    }

    // MARK: - Shown and focused

    /// The id of the terminal tab the copy at `path` showed last.
    func lastTabID(of path: URL) -> UUID? {
        lastShown[path]
    }

    /// Notes that `tab` came forward: a click on its copy's row brings it back.
    func noteShown(_ tab: TabModel) {
        if tab.content == .panes { lastShown[tab.workspacePath] = tab.id }
    }

    /// Forgets `tab`, which closed, as the one its copy showed last.
    func forget(_ tab: TabModel) {
        if lastShown[tab.workspacePath] == tab.id { lastShown[tab.workspacePath] = nil }
    }

    /// The next stamp of ``PaneModel/focusOrder``.
    func nextFocusOrder() -> Int {
        focusCount += 1
        return focusCount
    }

    // MARK: - Opening

    /// Notes that ``AppStore`` began loading the project and placing its tabs.
    func startOpening() {
        isOpening = true
    }

    /// Notes that the project's tabs are placed, and wakes what waited for them.
    func finishOpening() {
        isOpening = false
        let waiters = openingWaiters
        openingWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Returns once the project's tabs are placed; at once for a project already open.
    func untilOpened() async {
        guard isOpening else { return }
        await withCheckedContinuation { openingWaiters.append($0) }
    }

    // MARK: - Closed tabs of the main checkout

    /// Keeps a main checkout's tab that is closing with its layout, for ⇧⌘T.
    ///
    /// - Parameters:
    ///   - tab: The closing tab.
    ///   - layout: Its saved layout.
    ///   - own: The main checkout's tabs, `tab` among them.
    func noteClosed(_ tab: TabModel, layout: TabLayout, among own: [TabModel]) {
        let index = own.firstIndex { $0 === tab } ?? own.count
        closedMain.append(
            ClosedTab(
                id: tab.id,
                layout: layout,
                left: index > 0 ? own[index - 1].id : nil,
                right: index + 1 < own.count ? own[index + 1].id : nil,
                index: index
            )
        )
    }

    /// Takes the most recently closed tab of the main checkout, for ⇧⌘T to open again.
    func takeLastClosed() -> ClosedTab? {
        closedMain.popLast()
    }

    /// Notes that the closed tab `closed` is back under the id `id`.
    ///
    /// The tabs closed after it find it as their neighbour by the new one: a notice of the closed one cannot open it.
    func noteReopened(_ closed: ClosedTab, as id: UUID) {
        for index in closedMain.indices {
            if closedMain[index].left == closed.id { closedMain[index].left = id }
            if closedMain[index].right == closed.id { closedMain[index].right = id }
        }
    }

    /// Where in `tabs` a closed tab of the main checkout goes back.
    ///
    /// After the tab that was on its left; that one gone, before the one that was on its right; both gone, at its old
    /// index among the main tabs, clamped to how many there are now. The neighbours come first: tabs opened, closed or
    /// moved elsewhere since shift an index, not the tab next to it.
    ///
    /// - Parameters:
    ///   - closed: The tab to open again.
    ///   - tabs: Every tab of the project.
    ///   - own: The main checkout's tabs now.
    /// - Returns: The index in `tabs` to insert the tab at.
    static func reopenIndex(of closed: ClosedTab, in tabs: [TabModel], among own: [TabModel]) -> Int {
        func position(of id: UUID?) -> Int? {
            guard let id, let tab = own.first(where: { $0.id == id }) else { return nil }
            return tabs.firstIndex { $0 === tab }
        }
        if let left = position(of: closed.left) { return left + 1 }
        if let right = position(of: closed.right) { return right }
        if closed.index < own.count, let at = tabs.firstIndex(where: { $0 === own[closed.index] }) { return at }
        if let last = own.last, let at = tabs.firstIndex(where: { $0 === last }) { return at + 1 }
        return tabs.endIndex
    }

    // MARK: - Tabs a removal closed

    /// Keeps the agents' panes of a tab a removal closed under its trash batch.
    func retire(_ tab: RetiredTab, batch: UUID) {
        retired[batch, default: []].append(tab)
    }

    /// Takes the tabs the removal `batch` closed in the folders `keys`, to open them again.
    func takeRetired(batch: UUID, at keys: Set<String>) -> [RetiredTab] {
        let all = retired[batch] ?? []
        let back = all.filter { Self.isInside($0.workspacePath, anyOf: keys) }
        guard !back.isEmpty else { return [] }
        let left = all.filter { !Self.isInside($0.workspacePath, anyOf: keys) }
        retired[batch] = left.isEmpty ? nil : left
        return back
    }

    /// Forgets the tabs the removal `batch` closed in the folders `keys` that are gone, unless `undone` says Undo of
    /// the batch brings back the tab's folder.
    func forgetLostRetired(of batch: UUID, in keys: Set<String>, undone: (URL) -> Bool) {
        guard let all = retired[batch], !keys.isEmpty else { return }
        let left = all.filter { !Self.isInside($0.workspacePath, anyOf: keys) || undone($0.workspacePath) }
        retired[batch] = left.isEmpty ? nil : left
    }

    /// Forgets the tabs the removal `batch` closed: its Undo is over.
    func forgetRetired(of batch: UUID) {
        retired[batch] = nil
    }

    /// True when the removal `batch` closed tabs of agents in `folder` or inside it.
    func hasRetired(of batch: UUID, in folder: URL) -> Bool {
        let key = PathKey.normalized(folder)
        return retired[batch]?.contains { Self.isInside($0.workspacePath, anyOf: [key]) } == true
    }

    /// True when a removal closed the tab of the pane `id`, and its Undo or its stop may open it again.
    func keepsRetiredPane(_ id: UUID) -> Bool {
        retired.values.contains { $0.contains { $0.panes.contains { $0.id == id } } }
    }

    /// True when `folder` is one of the folders `keys` or inside one.
    private static func isInside(_ folder: URL, anyOf keys: Set<String>) -> Bool {
        let path = PathKey.normalized(folder)
        return keys.contains { PathKey.isWithin(path, $0) }
    }
}

/// A closed tab of the main checkout that ⇧⌘T can open again, and where it stood among the copy's tabs,
/// open or in the background.
struct ClosedTab {
    /// The id the tab had; the tabs closed before it may name it as their neighbour.
    var id: UUID
    var layout: TabLayout
    /// The ids of the tabs on either side of it when it closed.
    var left: UUID?
    var right: UUID?
    /// Its index among ``ProjectStore/mainTabs`` when it closed.
    var index: Int
}
