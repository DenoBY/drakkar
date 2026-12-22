import AppKit
import DrakkarCore
import DrakkarState

/// Window-level actions the Files views ask for: panels over the window and Review.
@MainActor
protocol FilesActions: AnyObject {
    /// Shows Open file (⇧⌘O).
    func openQuickly(_ project: ProjectStore)
    /// Shows Find in files (⇧⌘F), limited to a folder when one is given.
    func findInFiles(_ project: ProjectStore, folder: String?)
    /// Opens Review on a copy, on one file of it when given.
    func review(_ project: ProjectStore, _ copy: URL, file: String?)
    /// Puts the caret into the editor of the active tab (Return in the tree).
    func focusEditor(_ project: ProjectStore)
    /// Opens Rollback Changes on a copy with the files of `scope` checked, as Review's Rollback… does.
    func rollback(_ project: ProjectStore, _ copy: URL, scope: ReviewScope)
    /// The server of the project's place while it does not answer; `nil` while it does, and for this Mac's.
    func offline(_ project: ProjectStore) -> OfflineMachine?
    /// Reconnect of a server that does not answer.
    func reconnect(_ machine: String)
    /// The server the copy at `copy` of the project lives on, for its label; `nil` for this Mac's.
    func machine(of copy: URL, in project: ProjectStore) -> MachineSummary?
}

extension FilesActions {
    func findInFiles(_ project: ProjectStore) {
        findInFiles(project, folder: nil)
    }

    func offline(_ project: ProjectStore) -> OfflineMachine? { nil }

    func reconnect(_ machine: String) {}

    func machine(of copy: URL, in project: ProjectStore) -> MachineSummary? { nil }
}

/// The files of every project window: the tree of the Files panel (⇧⌘E), the editor of the file tabs, Open file and
/// Find in files.
///
/// The composition root creates one and puts it into ``WindowHooks/files``.
package final class FilesWorkAreaProvider: FilesPerformer, FilesActions {
    private let services: FilesServices
    private let videoCopies: any VideoCopies
    private weak var hooks: WindowHooks?
    private var stores: [URL: OpenFiles] = [:]
    private var workAreas: [URL: WeakView] = [:]
    private var isAskingAboutUnsaved = false

    /// Creates the provider; `videoCopies` writes the copies of servers' videos the players play, `hooks` lead to
    /// Review.
    package init(services: FilesServices, videoCopies: any VideoCopies, hooks: WindowHooks) {
        self.services = services
        self.videoCopies = videoCopies
        self.hooks = hooks
    }

    /// Puts the files into the window hooks.
    package func install() {
        hooks?.files = self
    }

    package func perform(_ action: FilesAction) {
        switch action {
        case .openFile(let project):
            openQuickly(project)
        case .findInFiles(let project):
            findInFiles(project, folder: nil)
        case .revealInFiles(let place, let item):
            store(for: place).reveal(item)
        case .openFileInEditor(let project, let url, let line):
            store(for: project).open(url: url, at: line.map { .line($0, column: 0, length: 0) })
        }
    }

    package func open(_ reference: FileReference, in project: ProjectStore, inFirstOf copies: [URL]) async -> Bool {
        await store(for: project).open(reference, inFirstOf: copies)
    }

    package func beforeClose(_ projects: [ProjectStore]) async -> Bool {
        let closing = projects.compactMap { stores[$0.id]?.store }
        guard await finish(closing) else { return false }
        // The window is going: its projects' Files state goes with it, so a later quit
        // does not save tabs the user chose not to save.
        for project in projects { stores[project.id] = nil }
        return true
    }

    /// Saves every open project's tabs before the app quits, asking about the ones that cannot
    /// be saved; false cancels the quit.
    package func prepareToQuit() async -> Bool {
        await finish(stores.values.filter { $0.project != nil }.map(\.store))
    }

    /// Saves the tabs of closing projects, asks once what to do with edits still not on disk,
    /// then stops their language servers and file watching; false when the user cancelled.
    private func finish(_ closing: [FilesStore]) async -> Bool {
        for store in closing { await store.saveAll() }
        let unsaved = closing.flatMap(\.unsavedTabs)
        if !unsaved.isEmpty {
            // Nowhere to ask, such as a quit from the Dock with every window closed: keep the edits.
            guard let window = window(for: closing) else { return false }
            // The question already on screen (a quit's, a window's close) gets the answer; this one waits for another try.
            guard !isAskingAboutUnsaved else { return false }
            isAskingAboutUnsaved = true
            let answer = await UnsavedDialog.ask(about: unsaved, in: window)
            isAskingAboutUnsaved = false
            switch answer {
            case .cancel:
                return false
            case .discard:
                for store in closing { store.discardUnsaved() }
            case .save:
                await saveOverDisk(closing)
                // Something still refused (a failed write, a binary file): ask again rather than lose it.
                if closing.contains(where: { !$0.unsavedTabs.isEmpty }) { return await finish(closing) }
            }
        }
        for store in closing { await store.shutdown() }
        return true
    }

    /// Writes every unsaved tab, also over the agent's version (the dialog's Save).
    private func saveOverDisk(_ closing: [FilesStore]) async {
        for store in closing {
            await store.saveOverDisk(store.unsavedTabs)
        }
    }

    /// A window to ask in: one showing a closing project, else any window of the app.
    private func window(for closing: [FilesStore]) -> NSWindow? {
        let shown = closing.compactMap { store in
            stores.first { $0.value.store === store && $0.value.project != nil }
                .flatMap { workAreas[$0.key]?.view?.window }
        }
        return shown.first ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible }
    }

    /// The Files state of a project, created on first use.
    package func store(for project: ProjectStore) -> FilesStore {
        // A closed project's language servers stop with it.
        for (id, closed) in stores where closed.project == nil {
            stores[id] = nil
            Task { await closed.store.languages.stopLanguageServers() }
        }
        if let open = stores[project.id], open.project === project { return open.store }
        // A place on a server reads its files and runs its language servers there.
        let store = FilesStore(project: project, services: project.placeScreens?.files ?? services)
        stores[project.id] = OpenFiles(store: store, project: project)
        return store
    }

    private struct OpenFiles {
        let store: FilesStore
        weak var project: ProjectStore?
    }

    // MARK: - WorkAreaProvider

    package func makeSidebar(for project: ProjectStore) -> NSView? {
        FilesSidebarView(store: store(for: project), project: project, actions: self)
    }

    package func makeWorkArea(for project: ProjectStore) -> NSView {
        let area = FilesWorkArea(
            store: store(for: project),
            project: project,
            actions: self,
            videoCopies: videoCopies
        )
        workAreas[project.id] = WeakView(view: area)
        return area
    }

    /// The window that shows the project: where its file editor or its view is, else the key window.
    private func window(of project: ProjectStore) -> NSWindow? {
        // Before any file tab the editor is not made yet: the window is the one whose view shows the project.
        workAreas[project.id]?.view?.window
            ?? NSApp.windows.first { window in
                window.contentView.map { Self.showsProject(project, in: $0) } ?? false
            }
            ?? NSApp.keyWindow ?? NSApp.mainWindow
    }

    /// True when `view` or a view inside it is the view of `project`.
    private static func showsProject(_ project: ProjectStore, in view: NSView) -> Bool {
        if let shown = view as? ProjectView { return shown.project === project }
        return view.subviews.contains { showsProject(project, in: $0) }
    }

    private struct WeakView {
        weak var view: NSView?
    }

    package func makeStatusBar(for project: ProjectStore) -> NSView? {
        FilesStatusBar(store: store(for: project), project: project) { [weak self, weak project] in
            guard let self, let project else { return nil }
            return self.offline(project)
        }
    }

    // MARK: - FilesActions

    func offline(_ project: ProjectStore) -> OfflineMachine? {
        hooks?.machines?.offline(place: project.project.root.path)
    }

    func reconnect(_ machine: String) {
        hooks?.machines?.machines.perform(.reconnect(machine))
    }

    func machine(of copy: URL, in project: ProjectStore) -> MachineSummary? {
        let thing: MarkedThing =
            copy == project.main.path ? .branch(project.project.root.path) : .workspace(copy.path)
        return hooks?.machines?.machine(of: thing)
    }

    func openQuickly(_ project: ProjectStore) {
        let store = store(for: project)
        store.start()
        guard let window = window(of: project) else { return }
        QuickOpenPanel(store: store, project: project, actions: self).show(in: window)
    }

    func findInFiles(_ project: ProjectStore, folder: String?) {
        let store = store(for: project)
        store.start()
        if let folder { store.search.scope = .folder(folder) }
        guard let window = window(of: project) else { return }
        FindInFilesPanel(store: store, project: project).show(in: window)
    }

    func review(_ project: ProjectStore, _ copy: URL, file: String?) {
        guard let workspace = project.workspace(at: copy) else { return }
        project.viewState.show(.workspaces)
        if let file {
            hooks?.perform(.reviewFile(project, workspace, path: file))
        } else {
            hooks?.perform(.review(project, workspace))
        }
    }

    func focusEditor(_ project: ProjectStore) {
        (workAreas[project.id]?.view as? FilesWorkArea)?.focusActiveEditor()
    }

    func rollback(_ project: ProjectStore, _ copy: URL, scope: ReviewScope) {
        guard let workspace = project.workspace(at: copy) else { return }
        hooks?.perform(.rollback(project, workspace, scope))
    }
}
