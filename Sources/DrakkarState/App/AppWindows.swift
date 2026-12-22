import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// A window frame in screen points, origin at the bottom left as AppKit has it.
package struct WindowGeometry: Sendable, Hashable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ frame: WindowFrame) {
        self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }

    var saved: WindowFrame {
        WindowFrame(x: x, y: y, width: width, height: height)
    }
}

/// A window: project tabs in its title bar, one of them shown.
@Observable
package final class WindowModel: Identifiable {
    package let id = UUID()
    // swiftlint:disable:next whole_store_carried - the open projects themselves
    package internal(set) var projects: [ProjectStore] = []
    package internal(set) var selectedProjectID: URL?
    /// True while the Inbox covers the project shown: it holds every project's items, so it stays over them all.
    var isInboxOpen = false
    /// Frame in screen points; the window reports it after moves and resizes.
    package var frame: WindowGeometry?

    init(frame: WindowGeometry? = nil) {
        self.frame = frame
    }

    /// The project shown in the window: the selected one, or the first.
    package var selectedProject: ProjectStore? {
        projects.first { $0.id == selectedProjectID } ?? projects.first
    }

    /// The window that holds the tab `project` shows in, the one with it in front first: a server's place shows in
    /// its project's tab and a hidden repository of a folder of several in the folder's, neither in ``projects``.
    package static func holding(_ project: ProjectStore, among windows: [WindowModel]) -> WindowModel? {
        let shown = project.owner ?? project
        let tab = shown.tabStore
        let holding = windows.filter { window in window.projects.contains { $0 === tab } }
        return holding.first { $0.selectedProject?.shownStore === shown } ?? holding.first
    }
}

/// What the windows ask of the app: to clear what the user now sees, and to save the windows a moment later.
@MainActor
protocol AppWindowsDelegate: AnyObject {
    func visibilityChanged()
    func scheduleSave()
}

/// The open projects and their windows: the project tabs of each, the one shown, the key window, and the windows the
/// UI is asked to bring forward.
@Observable
package final class AppWindows {
    package internal(set) var windows: [WindowModel] = [] {
        didSet {
            let open = Set(windows.map(\.id))
            for window in oldValue where !open.contains(window.id) { noticeCenter.windowClosed(.project(window.id)) }
        }
    }
    /// A window the UI should bring to the front, such as after a click on a notification.
    package internal(set) var windowToFocus: UUID?
    /// A window whose history of notices the UI should open, as after a click on a macOS notification.
    package internal(set) var historyToOpen: UUID?
    /// Whether Drakkar is the active app; the UI keeps it current.
    package var isActive = true {
        didSet {
            noticeCenter.isAppActive = isActive
            delegate?.visibilityChanged()
        }
    }
    /// The key window; the UI keeps it current.
    package var keyWindowID: UUID? {
        didSet { delegate?.visibilityChanged() }
    }
    /// True while the Settings window has the keyboard: what is told then goes in its stack.
    package var isSettingsInFront = false
    let noticeCenter: NoticeCenter
    /// Keeps the layout of a project that closes, for when it opens again.
    let knownProjects: KnownProjects
    /// The app, which clears what the user now sees and saves the windows.
    @ObservationIgnored weak var delegate: (any AppWindowsDelegate)?

    init(noticeCenter: NoticeCenter, knownProjects: KnownProjects) {
        self.noticeCenter = noticeCenter
        self.knownProjects = knownProjects
    }

    /// True while a window shows a project: Install in terminal needs one.
    package var hasProjectWindow: Bool {
        windows.contains { !$0.projects.isEmpty }
    }

    /// All open projects, window by window.
    package var projects: [ProjectStore] {
        windows.flatMap(\.projects)
    }

    /// Every project store: the open projects, each followed by the hidden members of a folder of several
    /// repositories.
    ///
    /// Work that follows git, copies, the trash or ports goes over these; what a window shows, over
    /// ``projects``.
    package var allStores: [ProjectStore] {
        projects.flatMap { [$0] + $0.members }
    }

    /// The stores of the repository at `root` among ``allStores``: a member and the project of its own
    /// window may both read it.
    func stores(at root: URL) -> [ProjectStore] {
        let key = PathKey.normalized(root)
        return allStores.filter { PathKey.normalized($0.project.root) == key }
    }

    /// True while `store` is open: in a window, or a member of a project that is.
    package func isOpen(_ store: ProjectStore) -> Bool {
        window(of: store.owner ?? store) != nil
    }

    /// The open project rooted at `root`.
    package func project(at root: URL) -> ProjectStore? {
        projects.first { PathKey.normalized($0.project.root) == PathKey.normalized(root) }
    }

    /// The open project at `root`, else the hidden member of an open folder of several that reads it.
    package func projectOrMember(at root: URL) -> ProjectStore? {
        project(at: root) ?? stores(at: root).first
    }

    /// The window that holds `project`, or the tab of the project whose place on a server it reads.
    package func window(of project: ProjectStore) -> WindowModel? {
        let tab = project.tabStore
        return windows.first { $0.projects.contains { $0 === tab } }
    }

    /// The window whose project tab shows `view`, that of the tab's store or of one of its places.
    package func window(of view: ProjectViewState) -> WindowModel? {
        let tab = view.tabView
        return windows.first { $0.projects.contains { $0.viewState === tab } }
    }

    /// The store each window shows in front: its project's own, or the store of the server's place its tab shows.
    var shownStores: [ProjectStore] {
        windows.compactMap { $0.selectedProject?.shownStore }
    }

    /// Shows `project` in its window and brings the window forward.
    ///
    /// - Parameters:
    ///   - project: The project to show.
    ///   - keepsInbox: True when the Inbox stays over it, as for a click on a project tab. Whatever else leads to
    ///     another project means to show it.
    package func select(_ project: ProjectStore, keepsInbox: Bool = false) {
        guard let window = window(of: project) else { return }
        // The project already shown keeps it: a late call must not close what the user has just opened.
        if !keepsInbox, window.selectedProject !== project { window.isInboxOpen = false }
        window.selectedProjectID = project.id
        windowToFocus = window.id
        delegate?.visibilityChanged()
        delegate?.scheduleSave()
    }

    /// Moves a project tab to `index` among the projects of `window`: dragged along its own title bar or into another
    /// window's.
    package func move(_ project: ProjectStore, to window: WindowModel, at index: Int) {
        guard let source = self.window(of: project) else { return }
        source.projects.removeAll { $0 === project }
        let position = max(0, min(index, window.projects.count))
        window.projects.insert(project, at: position)
        window.selectedProjectID = project.id
        if source.projects.isEmpty {
            windows.removeAll { $0 === source }
        } else if source !== window, source.selectedProjectID == project.id {
            source.selectedProjectID = source.projects.first?.id
        }
        delegate?.visibilityChanged()
        delegate?.scheduleSave()
    }

    /// Moves a project tab out into a new window (dropping a tab outside every window).
    @discardableResult
    package func detach(_ project: ProjectStore, frame: WindowGeometry?) -> WindowModel? {
        guard let source = window(of: project), source.projects.count > 1 else { return nil }
        let window = makeWindow(frame: frame)
        move(project, to: window, at: 0)
        return window
    }

    /// Forgets a window the user closed; its projects close with their terminals.
    package func closeWindow(_ window: WindowModel) {
        guard windows.contains(where: { $0 === window }) else { return }
        // The projects stay in the Welcome list; the next save leaves this window out.
        for project in window.projects {
            knownProjects.keepLayout(of: project)
            project.close()
        }
        windows.removeAll { $0 === window }
        delegate?.scheduleSave()
    }

    /// Closes one project tab of a window, as closing the window does for each of them.
    ///
    /// The tab next to it is shown; the window goes with its last project.
    package func closeProject(_ project: ProjectStore) {
        guard let window = window(of: project), let index = window.projects.firstIndex(where: { $0 === project })
        else { return }
        let wasSelected = window.selectedProject === project
        knownProjects.keepLayout(of: project)
        project.close()
        window.projects.remove(at: index)
        if window.projects.isEmpty {
            windows.removeAll { $0 === window }
        } else if wasSelected {
            window.selectedProjectID = window.projects[min(index, window.projects.count - 1)].id
            delegate?.visibilityChanged()
        }
        delegate?.scheduleSave()
    }

    /// Remembers where a window is, for the next launch.
    package func windowMoved(_ window: WindowModel, to frame: WindowGeometry) {
        guard window.frame != frame else { return }
        window.frame = frame
        delegate?.scheduleSave()
    }

    /// The UI took care of a focus request.
    package func focusHandled() {
        windowToFocus = nil
    }

    /// The UI opened the history ``historyToOpen`` asked for.
    package func historyRequestHandled() {
        historyToOpen = nil
    }

    func makeWindow(frame: WindowGeometry?) -> WindowModel {
        let window = WindowModel(frame: frame)
        windows.append(window)
        return window
    }

    // MARK: - What the user sees

    /// True when the user can see `tab`: Drakkar in front, its window key, the tab shown.
    ///
    /// A project's tab shows one of its places: the store of a server's place is in no window's ``WindowModel/projects``,
    /// and this Mac's store is not in front while the tab shows a server's place.
    package func isVisible(_ tab: TabModel, in project: ProjectStore) -> Bool {
        let view = project.viewState
        guard isActive, let window = window(of: project), window.id == keyWindowID,
            window.selectedProject?.shownStore === project, view.mode == .workspaces, !view.isInboxOpen
        else { return false }
        return project.activeTabID == tab.id
    }

    /// True when the user looks at a tab of `workspace`: Drakkar in front, its window key, the project
    /// shown in Workspaces, a tab of the workspace in front.
    package func isWatching(_ workspace: WorkspaceModel, in project: ProjectStore) -> Bool {
        guard let tab = project.activeTab, isVisible(tab, in: project) else { return false }
        return project.workspace(of: tab) === workspace
    }

    /// Takes the ring off the tab the user now sees in front.
    func markVisibleSeen() {
        for project in shownStores {
            if let tab = project.activeTab, isVisible(tab, in: project) { project.markSeen(tab) }
        }
    }
}
