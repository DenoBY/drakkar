import AppKit
import DrakkarCore
import DrakkarState

/// Keeps one project window per ``WindowModel`` and shows the Open folder window when none is open.
@MainActor
package final class WindowCoordinator {
    private let store: AppStore
    private let pool: TerminalPool
    private let hooks: WindowHooks
    private var controllers: [UUID: ProjectWindowController] = [:]
    private var openFolderWindow: OpenFolderWindow?
    private var loop: ObservationLoop?

    /// Creates the coordinator; call ``start()`` once the app is launched.
    package init(store: AppStore, pool: TerminalPool, hooks: WindowHooks) {
        self.store = store
        self.pool = pool
        self.hooks = hooks
    }

    /// Starts following the store's windows.
    package func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    /// The project window in front, if any.
    package var frontController: ProjectWindowController? {
        let key = NSApp.keyWindow ?? NSApp.mainWindow
        return controllers.values.first { $0.window === key }
    }

    /// Asks for a folder and opens it as a project, in the front window or a new one.
    package func openFolder(in window: WindowModel? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a project folder"
        let target = window ?? frontController?.model
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let project = await self.store.open(url, in: target)
                self.store.select(project)
            }
        }
    }

    private func sync() {
        let windows = store.windows
        let alive = Set(windows.map(\.id))
        for (id, controller) in controllers where !alive.contains(id) {
            controllers[id] = nil
            controller.close()
        }
        for model in windows where controllers[model.id] == nil {
            let controller = ProjectWindowController(model: model, store: store, pool: pool, hooks: hooks)
            controller.onOpenFolder = { [weak self, weak model] in self?.openFolder(in: model) }
            controllers[model.id] = controller
            controller.showWindow(nil)
        }
        if store.isReady, windows.isEmpty {
            if openFolderWindow == nil {
                let window = OpenFolderWindow { [weak self] in self?.openFolder() }
                window.makeKeyAndOrderFront(nil)
                openFolderWindow = window
            }
        } else if let openFolderWindow {
            openFolderWindow.orderOut(nil)
            self.openFolderWindow = nil
        }
    }
}

/// The window shown when no project is open: one button to open a folder.
///
/// A stand-in until the Welcome screen exists.
final class OpenFolderWindow: NSWindow {
    private static let width: CGFloat = 520
    private static let height: CGFloat = 340

    init(onOpen: @escaping () -> Void) {
        super.init(
            // Small enough to read as a prompt, not a project window.
            contentRect: NSRect(origin: .zero, size: NSSize(width: Self.width, height: Self.height)),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        appearance = NSAppearance(named: .darkAqua)
        backgroundColor = Theme.Color.surfaceChrome.nsColor
        isReleasedWhenClosed = false
        let open = ChromeButton("Open folder…", style: .primary, onPress: onOpen)
        open.keyHint = nil
        let content = EmptyStateView(
            glyph: ("✻", Theme.Color.accent),
            title: "Drakkar",
            message: "Open a project folder to start. A git repository gets workspaces and review.",
            detail: "⌘O",
            actions: [open]
        )
        contentView = content
        center()
    }
}
