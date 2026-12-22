import AppKit
import DrakkarModel
import DrakkarState

/// The Sessions mode (⌘2) of the project window: the list of sessions, or one session read in place.
///
/// The mode has no side panel; the status bar shows the mode's counts and keys.
package final class SessionsMode: WorkAreaProvider {
    /// One store per project, shared by its work area and status bar; the work area keeps it alive.
    private let stores = NSMapTable<ProjectStore, SessionsStore>.weakToWeakObjects()

    /// Creates the provider for ``WindowHooks/sessions``.
    package init() {}

    /// The machines of the sessions, for their labels and the Machine filter; `nil` lists this Mac's alone.
    package var machines: MachineMarks?

    private func store(for project: ProjectStore) -> SessionsStore {
        if let store = stores.object(forKey: project) { return store }
        let store = SessionsStore(project: project)
        stores.setObject(store, forKey: project)
        return store
    }

    package func makeSidebar(for project: ProjectStore) -> NSView? {
        nil
    }

    package func makeWorkArea(for project: ProjectStore) -> NSView {
        SessionsArea(store: store(for: project), project: project, machines: machines)
    }

    package func makeStatusBar(for project: ProjectStore) -> NSView? {
        SessionsStatusBar(store: store(for: project), project: project)
    }
}

/// The work area of the Sessions mode: the list, or the Session screen of the session being read.
///
/// The store follows the files on disk only while the area is on screen.
private final class SessionsArea: NSView {
    private let store: SessionsStore
    private let project: ProjectStore
    private let list: SessionListScreen
    private var screen: SessionScreen?
    private var loop: ObservationLoop?
    private var isFollowing = false

    init(store: SessionsStore, project: ProjectStore, machines: MachineMarks?) {
        self.store = store
        self.project = project
        list = SessionListScreen(store: store, project: project, machines: machines)
        super.init(frame: .zero)
        addSubview(list)
        loop = ObservationLoop { [weak self] in self?.render() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    private func render() {
        let viewer = store.viewer
        if let viewer, screen.map({ $0.viewer !== viewer }) ?? true {
            screen?.removeFromSuperview()
            let screen = SessionScreen(store: store, project: project, viewer: viewer)
            addSubview(screen)
            self.screen = screen
            screen.frame = bounds
            list.isHidden = true
            screen.focusTranscript()
        } else if viewer == nil, let screen {
            screen.removeFromSuperview()
            self.screen = nil
            list.isHidden = false
            list.focusList()
        }
    }

    // MARK: - On screen or not

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followIfVisible()
        if window != nil, !isHiddenOrHasHiddenAncestor { focus() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        followIfVisible()
        focus()
    }

    override func viewDidHide() {
        super.viewDidHide()
        followIfVisible()
    }

    private func followIfVisible() {
        let visible = window != nil && !isHiddenOrHasHiddenAncestor
        guard visible != isFollowing else { return }
        isFollowing = visible
        if visible { store.resume() } else { store.pause() }
    }

    private func focus() {
        // After the window has finished switching modes, or the terminal keeps the keyboard.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isHiddenOrHasHiddenAncestor else { return }
            if let screen = self.screen { screen.focusTranscript() } else { self.list.focusList() }
        }
    }

    // MARK: - Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !isHiddenOrHasHiddenAncestor else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.shortcutCharacters == "f" {
            if let screen { screen.setFind(open: true) } else { list.focusQuery() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func layout() {
        super.layout()
        list.frame = bounds
        screen?.frame = bounds
    }
}

extension SessionsArea: SessionMenuCommands, NSMenuItemValidation {
    func toggleFavouriteSession(_ sender: Any?) {
        guard !isHiddenOrHasHiddenAncestor, let id = store.favouriteTarget else { return }
        store.toggleFavourite(id)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(toggleFavouriteSession(_:)) else { return true }
        let target = isHiddenOrHasHiddenAncestor ? nil : store.favouriteTarget
        let isFavourite = target.map(store.favourites.contains) ?? false
        menuItem.title = isFavourite ? "Remove from Favourites" : "Add to Favourites"
        return target != nil
    }
}

/// The status bar of the Sessions mode: counts on the list, the session's facts on the Session screen.
private final class SessionsStatusBar: SessionsBarView {
    private let store: SessionsStore
    private let project: ProjectStore
    private var rendering: VisibleRendering?

    init(store: SessionsStore, project: ProjectStore) {
        self.store = store
        self.project = project
        super.init(activities: project.windowApp?.activitiesApp.activities)
        rendering = VisibleRendering(self) { [weak self] in self?.render() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        rendering?.viewDidUnhide()
    }

    private func render() {
        // The title bar shows the main checkout's branch; the bar adds only what differs.
        let branch: [NSAttributedString] =
            project.repository.hasRepositories ? [] : [StatusText.make("no git")]
        guard let viewer = store.viewer else {
            guard let listed = store.listed else {
                let loading = store.isLoadingShown ? [StatusText.make("Loading sessions…")] : []
                show(left: branch + loading, right: [])
                return
            }
            let sessions = plural(listed.total, "session")
            show(
                left: branch + [StatusText.make("\(sessions) · \(listed.live) live")],
                right: [
                    KeyHintLine.attributed([
                        KeyHint("↑↓", "select"),
                        KeyHint("↵", "view, or go to a live tab"),
                        KeyHint("Esc", "clear filters"),
                    ])
                ]
            )
            return
        }
        let summary = viewer.summary
        let row = store.row(of: summary)
        let agent = summary.agent
        let prompt =
            viewer.currentPrompt.map { "prompt \($0 + 1) of \(viewer.outline.count)" }
            ?? "\(viewer.outline.count) prompts"
        show(
            left: (row.branch == project.mainName ? [] : [StatusText.make(row.branch, mark: "⎇")]) + [
                StatusText.make(
                    "\(agent.name) · session \(viewer.shortID)",
                    mark: agent.mark,
                    markColor: agent.markColor
                ),
                StatusText.make(prompt),
            ],
            right: [
                KeyHintLine.attributed([KeyHint("Esc", "back to sessions")]),
                StatusText.make(row.liveness.isLive ? "live" : "read-only"),
                StatusText.make(
                    SessionDates.span(from: summary.startedAt, to: summary.updatedAt, now: Date(), calendar: .current)
                ),
            ]
        )
    }
}
