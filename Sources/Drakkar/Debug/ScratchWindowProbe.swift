import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import os

/// The real app under a scratch root, activated like any app, for a driver in another process that checks the
/// Scratch window with real keys.
///
/// Run with `DRAKKAR_HARNESS=scratch-window-probe`, `DRAKKAR_SCRATCH_PROBE_ROOT=<folder>` and
/// `DRAKKAR_FAKE_CLAUDE=<program standing in for claude>`. Data and home are under the root, as for a scenario.
/// A scenario cannot do this: its windows are never key, so it cannot prove what real activation does.
///
/// The app opens `<root>/project` as a project, keeps what the driver reads in `<root>/probe/state.json`, and does
/// what `<root>/probe/command.json` asks.
@MainActor
final class ScratchWindowProbe {
    /// The value of `DRAKKAR_HARNESS` that runs the probe.
    static let harness = "scratch-window-probe"
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    private static let tick = Duration.milliseconds(50)

    let environment: LaunchEnvironment
    private let root: URL
    private var app: ScenarioApp?
    private var keyMonitor: Any?
    private var keysSeen = 0
    private var lastKey = ""
    private var lastCommand = 0
    private var lastResult = ""
    private var written: Data?
    private var dialog: DialogView?

    private var folder: URL { root.appending(path: "probe", directoryHint: .isDirectory) }

    private init(root: URL, fakeClaude: URL) {
        self.root = root
        var environment = LaunchEnvironment.scenario(root: root, fakeClaude: fakeClaude)
        // This run is about real activation, unlike a scenario.
        environment.activatesApp = true
        self.environment = environment
    }

    /// The probe the environment asks for, with its root emptied; `nil` when it cannot run.
    static func requested(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScratchWindowProbe? {
        guard let path = environment["DRAKKAR_FAKE_CLAUDE"], let fake = URL(absolutePath: path, isDirectory: false)
        else {
            log.error("Scratch window probe: no stand-in claude")
            return nil
        }
        do {
            let root = try ScenarioRoot.prepare(environment["DRAKKAR_SCRATCH_PROBE_ROOT"])
            return ScratchWindowProbe(root: root.url, fakeClaude: fake)
        } catch {
            log.error("Scratch window probe: root not prepared: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Takes the data folder under the root, which only this run uses.
    func holdFolder() -> InstanceLock? {
        guard case .owner(let lock)? = try? InstanceLock.claim(environment.folder) else { return nil }
        return lock
    }

    /// Opens the project, then reports and obeys until the driver ends the process.
    func perform(on app: ScenarioApp) async {
        self.app = app
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let project = root.appending(path: "project", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.keysSeen += 1
                self?.lastKey = "\(event.keyCode) \(event.modifierFlags.rawValue)"
                return event
            }
            while !(app.delegate.launched && app.store.isReady) { try await Task.sleep(for: Self.tick) }
            app.store.select(await app.store.open(project))
            while true {
                obey()
                report()
                try await Task.sleep(for: Self.tick)
            }
        } catch {
            Self.log.error("Scratch window probe stopped: \(String(describing: error), privacy: .private)")
        }
    }

    // MARK: - Windows

    private var scratchWindow: NSWindow? {
        NSApp.windows.first { $0.windowController is ScratchWindowController }
    }

    private var projectWindow: NSWindow? {
        NSApp.windows.first { $0.windowController is ProjectWindowController }
    }

    private var welcomeWindow: NSWindow? {
        NSApp.windows.first { $0.windowController is WelcomeWindowController }
    }

    private func kind(of window: NSWindow?) -> String {
        guard let window else { return "" }
        switch window.windowController {
        case is ScratchWindowController: return "scratch"
        case is ProjectWindowController: return "project"
        case is WelcomeWindowController: return "welcome"
        case is SettingsWindowController: return "settings"
        default: return String(describing: type(of: window))
        }
    }

    // MARK: - What the driver reads

    private func report() {
        let object: [String: Any] = [
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "isActive": NSApp.isActive,
            "key": kind(of: NSApp.keyWindow),
            "main": kind(of: NSApp.mainWindow),
            "ordered": NSApp.orderedWindows.filter(\.isVisible).map(windowFacts),
            "scratch": scratchFacts(),
            "project": projectFacts(),
            "targets": targetFacts(),
            "menuEnabled": menuFacts(),
            "windowsMenu": NSApp.windowsMenu?.items.map(\.title).filter { !$0.isEmpty } ?? [],
            "keysSeen": keysSeen,
            "lastKey": lastKey,
            "lastCommand": lastCommand,
            "lastResult": lastResult,
            "openPanelOpen": NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            data != written
        else { return }
        written = data
        try? data.write(to: folder.appending(path: "state.json"), options: .atomic)
    }

    private func windowFacts(_ window: NSWindow) -> [String: Any] {
        [
            "kind": kind(of: window),
            "number": window.windowNumber,
            "level": window.level.rawValue,
            "onActiveSpace": window.isOnActiveSpace,
        ]
    }

    private func scratchFacts() -> [String: Any] {
        guard let store = app?.store, let window = scratchWindow else { return [:] }
        let scratch = store.scratch
        let frame = window.frame
        return [
            "isShown": scratch.isShown,
            "isKey": scratch.isKey,
            "isVisible": scratch.isVisible,
            "wantsKeyboard": scratch.wantsKeyboard,
            "pane": scratch.pane?.id.uuidString ?? "",
            "windowVisible": window.isVisible,
            "onActiveSpace": window.isOnActiveSpace,
            "number": window.windowNumber,
            "level": window.level.rawValue,
            "behavior": window.collectionBehavior.rawValue,
            "frame": [frame.minX, frame.minY, frame.width, frame.height],
            "savedFrame": store.scratchWindowFrame.map { [$0.x, $0.y, $0.width, $0.height] } ?? [],
            "firstResponder": window.firstResponder.map { String(describing: type(of: $0)) } ?? "",
            "overlayPresenting": OverlayHost.of(window)?.isPresenting == true,
            "closeEnabled": window.standardWindowButton(.closeButton)?.isEnabled == true,
            "miniaturizeEnabled": window.standardWindowButton(.miniaturizeButton)?.isEnabled == true,
            "zoomEnabled": window.standardWindowButton(.zoomButton)?.isEnabled == true,
        ]
    }

    private func projectFacts() -> [String: Any] {
        guard let store = app?.store, let window = projectWindow else { return [:] }
        let project = store.windows.first?.selectedProject
        return [
            "mode": project.map { String(describing: $0.mode) } ?? "",
            "sidebarHidden": project?.isSidebarHidden == true,
            "tabs": project?.tabs.count ?? 0,
            "panes": project?.activeTab?.orderedPanes.count ?? 0,
            "isFullScreen": window.styleMask.contains(.fullScreen),
            "onActiveSpace": window.isOnActiveSpace,
            "number": window.windowNumber,
            "windowVisible": window.isVisible,
        ]
    }

    private static let watchedActions = [
        "showWorkspaces:", "showSessions:", "closePane:", "toggleScratch:", "toggleFullScreen:", "performZoom:",
        "performMiniaturize:", "performClose:", "openFolder:",
    ]

    private func targetFacts() -> [String: String] {
        var facts: [String: String] = [:]
        for action in Self.watchedActions {
            let target = NSApp.target(forAction: Selector(action), to: nil, from: nil)
            facts[action] = target.map { String(describing: type(of: $0)) } ?? ""
        }
        return facts
    }

    private func menuFacts() -> [String: Bool] {
        guard let menu = NSApp.mainMenu else { return [:] }
        var facts: [String: Bool] = [:]
        for action in Self.watchedActions {
            guard let item = Self.item(with: Selector(action), in: menu) else { continue }
            item.menu?.update()
            facts[action] = item.isEnabled
        }
        return facts
    }

    private static func item(with action: Selector, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.action == action { return item }
            if let submenu = item.submenu, let found = Self.item(with: action, in: submenu) { return found }
        }
        return nil
    }

    // MARK: - What the driver asks

    private func obey() {
        let file = folder.appending(path: "command.json")
        guard let data = try? Data(contentsOf: file),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let id = object["id"] as? Int, id > lastCommand, let verb = object["verb"] as? String
        else { return }
        lastCommand = id
        lastResult = run(verb, argument: object["arg"] as? String ?? "")
    }

    private func run(_ verb: String, argument: String) -> String {
        switch verb {
        case "key": return postKey(argument)
        case "make-key": return makeKey(argument)
        case "press-red": return press(.closeButton)
        case "press-yellow": return press(.miniaturizeButton)
        case "press-green": return press(.zoomButton)
        case "double-click-header": return doubleClickHeader()
        case "notification-click":
            app?.store.showScratch()
            return "ok"
        case "rail-switch":
            app?.store.scratch.switchShown()
            return "ok"
        case "present-dialog": return presentDialog()
        case "dismiss-dialog":
            dialog?.close()
            dialog = nil
            return "ok"
        case "open-folder": return pressOpenFolder()
        case "cancel-open-panel": return cancelOpenPanel()
        case "close-project-window":
            projectWindow?.performClose(nil)
            return "ok"
        case "move-scratch": return moveScratch(argument)
        case "set-behavior": return setBehavior(argument)
        case "project-on-all-desktops":
            projectWindow?.collectionBehavior = argument == "yes" ? [.canJoinAllSpaces] : []
            return "ok"
        default: return "unknown verb \(verb)"
        }
    }

    /// Posts a key to this app's own event queue: it goes through `NSApplication.sendEvent` like any key and cannot
    /// reach another app. `argument` is the key code, the flags' raw value and the characters.
    private func postKey(_ argument: String) -> String {
        let parts = argument.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count == 3, let code = UInt16(parts[0]), let flags = UInt(parts[1]) else { return "bad key" }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
                context: nil,
                characters: parts[2],
                charactersIgnoringModifiers: parts[2],
                isARepeat: false,
                keyCode: code
            )
            guard let event else { return "no event" }
            NSApp.postEvent(event, atStart: false)
        }
        return "ok"
    }

    private func makeKey(_ argument: String) -> String {
        let window: NSWindow? =
            switch argument {
            case "project": projectWindow
            case "scratch": scratchWindow
            case "welcome": welcomeWindow
            default: nil
            }
        guard let window else { return "no such window" }
        window.makeKeyAndOrderFront(nil)
        return "ok"
    }

    private func press(_ button: NSWindow.ButtonType) -> String {
        guard let button = scratchWindow?.standardWindowButton(button) else { return "no button" }
        button.performClick(nil)
        return "ok"
    }

    private func doubleClickHeader() -> String {
        guard let window = scratchWindow else { return "no window" }
        let point = NSPoint(x: window.frame.width / 2, y: window.frame.height - 10)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 2,
                pressure: 1
            )
            guard let event else { return "no event" }
            window.sendEvent(event)
        }
        return "ok"
    }

    private func presentDialog() -> String {
        guard let window = scratchWindow else { return "no window" }
        let shown = DialogView(title: "Probe", width: 320, body: ProbeDialogBody(), hint: [], buttons: [])
        shown.show(in: window)
        dialog = shown
        return "ok"
    }

    /// Picks File › Open Folder…, which has no key of its own unless the user gave it one in the keymap.
    private func pressOpenFolder() -> String {
        guard let menu = NSApp.mainMenu, let item = Self.item(with: #selector(AppDelegate.openFolder(_:)), in: menu),
            let parent = item.menu
        else { return "no such item" }
        parent.update()
        guard item.isEnabled else { return "item off" }
        parent.performActionForItem(at: parent.index(of: item))
        return "ok"
    }

    private func cancelOpenPanel() -> String {
        guard let panel = NSApp.windows.first(where: { $0 is NSOpenPanel && $0.isVisible }) as? NSOpenPanel else {
            return "no panel"
        }
        panel.cancel(nil)
        return "ok"
    }

    private func moveScratch(_ argument: String) -> String {
        let numbers = argument.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 4, let window = scratchWindow else { return "bad frame" }
        window.setFrame(NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]), display: true)
        return "ok"
    }

    private func setBehavior(_ argument: String) -> String {
        guard let window = scratchWindow else { return "no window" }
        switch argument {
        case "auxiliary": window.collectionBehavior = [.fullScreenAuxiliary]
        case "auxiliary+move": window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        default: return "unknown behavior"
        }
        return "ok"
    }
}

/// The empty body of the dialog the probe puts over the Scratch window.
private final class ProbeDialogBody: NSView, DialogBody {
    func height(forWidth width: CGFloat) -> CGFloat { 20 }
}
