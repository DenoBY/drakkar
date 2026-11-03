import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import UserNotifications
import os

/// The real app with the user's real `claude`, activated like any app, for a driver in another process that checks
/// the Scratch window with real keys and clicks.
///
/// Run with `DRAKKAR_HARNESS=scratch-window-probe`, `DRAKKAR_SCRATCH_PROBE_ROOT=<folder>`,
/// `DRAKKAR_SUPPORT_DIR=<folder>/support` and `DRAKKAR_SCRATCH_PROBE_MODEL=<model of the agent's questions>`, in a
/// bundle of its own. It refuses any other data folder and the everyday bundle id: without the variable the app would
/// run on the user's real data. The home folder and `~/.claude` are the user's: the agent needs their login.
///
/// The app starts on Welcome, keeps what the driver reads in `<root>/probe/state.json`, and does what
/// `<root>/probe/command.json` asks.
@MainActor
final class ScratchWindowProbe {
    /// The value of `DRAKKAR_HARNESS` that runs the probe.
    static let harness = "scratch-window-probe"
    private static let everydayBundleID = "dev.drakkar"
    /// The launch's own variables that came from elsewhere when the driver was started in a pane of the user's Drakkar.
    private static var removedVariables: [String] = []
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    private static let tick = Duration.milliseconds(100)
    private static let textLimit = 6000

    let environment: LaunchEnvironment
    private let root: URL
    private var app: ScenarioApp?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var keysSeen = 0
    private var clicksSeen = 0
    private var lastCommand = 0
    private var lastResult = ""
    private var written: Data?
    private var notificationFacts: [String: Any] = [:]

    private var folder: URL { root.appending(path: "probe", directoryHint: .isDirectory) }

    private init(root: URL, model: String) {
        self.root = root
        let support = AppSupportFolder(url: root.appending(path: "support", directoryHint: .isDirectory))
        var environment = LaunchEnvironment.user(folder: support)
        environment.checksForUpdates = false
        environment.playsSounds = false
        environment.processVariables = ["ANTHROPIC_MODEL": model]
        self.environment = environment
    }

    /// The probe the environment asks for, with its root emptied; `nil` when it cannot run.
    static func requested(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScratchWindowProbe? {
        guard Bundle.main.bundleIdentifier != everydayBundleID,
            let rootPath = environment["DRAKKAR_SCRATCH_PROBE_ROOT"],
            environment["DRAKKAR_SUPPORT_DIR"] == rootPath + "/support",
            let model = environment["DRAKKAR_SCRATCH_PROBE_MODEL"], !model.isEmpty
        else {
            log.error("Scratch window probe: not a bundle, data folder and model of its own")
            return nil
        }
        do {
            let root = try ScenarioRoot.prepare(rootPath)
            clearInheritedVariables(from: environment)
            return ScratchWindowProbe(root: root.url, model: model)
        } catch {
            log.error("Scratch window probe: root not prepared: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    /// Leaves the agent no hook address, token or session of a Drakkar or agent the driver was started under.
    private static func clearInheritedVariables(from environment: [String: String]) {
        removedVariables = environment.keys.filter { $0.hasPrefix("DRAKKAR_") }.sorted()
        for name in removedVariables { unsetenv(name) }
        SessionEnvironment.scrubProcess()
    }

    /// Takes the data folder under the root, which only this run uses.
    func holdFolder() -> InstanceLock? {
        guard case .owner(let lock)? = try? InstanceLock.claim(environment.folder) else { return nil }
        return lock
    }

    /// Reports and obeys until the driver ends the process.
    func perform(on app: ScenarioApp) async {
        self.app = app
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.keysSeen += 1
                return event
            }
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                self?.clicksSeen += 1
                return event
            }
            while !(app.delegate.launched && app.store.isReady) { try await Task.sleep(for: Self.tick) }
            while true {
                obey()
                report()
                try await Task.sleep(for: Self.tick)
            }
        } catch {
            Self.log.error("Scratch window probe stopped: \(String(describing: error), privacy: .private)")
        }
    }

    private var project: URL { root.appending(path: "project", directoryHint: .isDirectory) }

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

    private static func subtree(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree(of:))
    }

    // MARK: - What the driver reads

    private func report() {
        let inherited = ProcessInfo.processInfo.environment.keys.filter { $0.hasPrefix("DRAKKAR_") }
        let object: [String: Any] = [
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "bundle": Bundle.main.bundleIdentifier ?? "",
            "support": environment.folder.url.path(percentEncoded: false),
            "inheritedVariables": inherited.sorted(),
            "removedVariables": Self.removedVariables,
            "isActive": NSApp.isActive,
            "key": kind(of: NSApp.keyWindow),
            "main": kind(of: NSApp.mainWindow),
            "ordered": NSApp.orderedWindows.filter(\.isVisible).map(windowFacts),
            "scratch": scratchFacts(),
            "project": projectFacts(),
            "rects": rects(),
            "screens": NSScreen.screens.map(\.visibleFrame).map { [$0.minX, $0.minY, $0.width, $0.height] },
            "keysSeen": keysSeen,
            "clicksSeen": clicksSeen,
            "lastCommand": lastCommand,
            "lastResult": lastResult,
            "openPanelOpen": NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible },
            "notifications": notificationFacts,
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
        guard let store = app?.store else { return [:] }
        let scratch = store.scratch
        var facts: [String: Any] = [
            "isShown": scratch.isShown,
            "isKey": scratch.isKey,
            "isVisible": scratch.isVisible,
            "screen": String(describing: scratch.screen),
            "status": String(describing: scratch.status),
            "word": scratch.statusWord,
            "unseen": scratch.unseenEvent.map { String(describing: $0) } ?? "",
            "isBusy": scratch.isBusy,
            "session": scratch.currentSession ?? "",
        ]
        if let pane = scratch.pane {
            facts["pane"] = pane.id.uuidString
            facts["isStarting"] = pane.isStarting
            facts["hookURL"] = pane.command?.environment[DrakkarEnvironment.hookURL] ?? ""
            if let code = pane.exit?.code { facts["exitCode"] = Int(code) }
            let terminal = app?.pool.existingTerminal(for: pane.id)
            facts["text"] = String((terminal?.readVisibleText() ?? "").suffix(Self.textLimit))
            if let process = terminal?.foregroundProcessID { facts["foregroundPID"] = Int(process) }
        }
        guard let window = scratchWindow else { return facts }
        let frame = window.frame
        facts["windowVisible"] = window.isVisible
        facts["onActiveSpace"] = window.isOnActiveSpace
        facts["number"] = window.windowNumber
        facts["level"] = window.level.rawValue
        facts["frame"] = [frame.minX, frame.minY, frame.width, frame.height]
        facts["firstResponder"] = window.firstResponder.map { String(describing: type(of: $0)) } ?? ""
        facts["overlayPresenting"] = OverlayHost.of(window)?.isPresenting == true
        if let content = window.contentView, window.isVisible {
            facts["buttons"] = Self.subtree(of: content).compactMap { $0 as? ChromeButton }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty }.map(\.title)
        }
        return facts
    }

    private func projectFacts() -> [String: Any] {
        guard let store = app?.store, let window = projectWindow else { return [:] }
        let project = store.windows.first?.selectedProject
        return [
            "mode": project.map { String(describing: $0.mode) } ?? "",
            "sidebarHidden": project?.isSidebarHidden == true,
            "tabs": project?.tabs.count ?? 0,
            "isFullScreen": window.styleMask.contains(.fullScreen),
            "onActiveSpace": window.isOnActiveSpace,
            "number": window.windowNumber,
            "windowVisible": window.isVisible,
        ]
    }

    /// Where the buttons the driver clicks are, in the coordinates of events: from the top left of the main display.
    private func rects() -> [String: [Double]] {
        var rects: [String: [Double]] = [:]
        if let content = projectWindow?.contentView {
            let rail = Self.subtree(of: content).compactMap { $0 as? ModeRail }.first
            let button = rail.flatMap { rail in
                Self.subtree(of: rail).first {
                    $0.isAccessibilityElement() && $0.accessibilityRole() == .button
                        && $0.accessibilityLabel() == ScratchStore.name
                }
            }
            if let button { rects["rail"] = Self.globalRect(of: button) }
        }
        if let content = scratchWindow?.contentView, scratchWindow?.isVisible == true,
            let history = Self.subtree(of: content).first(where: { $0 is ScratchHistoryButton })
        {
            rects["history"] = Self.globalRect(of: history)
        }
        return rects
    }

    private static func globalRect(of view: NSView) -> [Double] {
        guard let window = view.window, let main = NSScreen.screens.first else { return [] }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        return [rect.minX, main.frame.height - rect.maxY, rect.width, rect.height]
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
        guard let app else { return "not ready" }
        switch verb {
        case "open-project":
            Task { app.store.select(await app.store.open(project)) }
            return "ok"
        case "type": return sendToAgent(argument)
        case "key": return postKey(argument)
        case "press-change-folder": return pressChangeFolder()
        case "scratch-new":
            app.store.scratch.new()
            return "ok"
        case "make-key": return makeKey(argument)
        case "rail-switch":
            app.store.scratch.switchShown()
            return "ok"
        case "arrange": return arrange()
        case "open-settings":
            app.delegate.hooks.openSettings?(argument)
            return "ok"
        case "open-folder": return pressOpenFolder()
        case "cancel-open-panel": return cancelOpenPanel()
        case "close-project-window":
            projectWindow?.performClose(nil)
            return "ok"
        case "move-scratch": return moveScratch(argument)
        case "project-on-all-desktops":
            projectWindow?.collectionBehavior = argument == "yes" ? [.canJoinAllSpaces] : []
            return "ok"
        case "notifications":
            readNotifications()
            return "ok"
        default: return "unknown verb \(verb)"
        }
    }

    /// Sends `text` and Return to the agent's terminal: only this terminal can get it, whatever is in front.
    private func sendToAgent(_ text: String) -> String {
        guard let pane = app?.store.scratch.pane, let terminal = app?.pool.existingTerminal(for: pane.id) else {
            return "no terminal"
        }
        terminal.sendText(text, submit: true)
        return "ok"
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

    private var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.windowController is SettingsWindowController }
    }

    /// Presses Change… on Settings › Scratch from inside the app, as VoiceOver presses it; it needs no permission.
    ///
    /// SwiftUI builds the tree only after it is asked to, so a first call can answer `not found`.
    private func pressChangeFolder() -> String {
        guard let settingsWindow else { return "no Settings" }
        AccessibleElement.exposeSwiftUI()
        let buttons = AccessibleElement.all(in: settingsWindow).filter { $0.role == .button && $0.reads("Change…") }
        guard let change = buttons.first else { return "not found" }
        return change.press() ? "ok" : "refused"
    }

    private func makeKey(_ argument: String) -> String {
        let window: NSWindow? =
            switch argument {
            case "project": projectWindow
            case "scratch": scratchWindow
            case "welcome": welcomeWindow
            case "settings": settingsWindow
            default: nil
            }
        guard let window else { return "no such window" }
        window.makeKeyAndOrderFront(nil)
        return "ok"
    }

    /// Puts the project at the left of the screen and Scratch at its top right, clear of the project's rail.
    private func arrange() -> String {
        guard let screen = NSScreen.main?.visibleFrame, let projectWindow, let scratchWindow else {
            return "no windows"
        }
        let projectFrame = NSRect(
            x: screen.minX,
            y: screen.minY,
            width: min(1100, screen.width),
            height: min(800, screen.height)
        )
        projectWindow.setFrame(projectFrame, display: true)
        let size = NSSize(width: 600, height: 400)
        let origin = NSPoint(x: screen.maxX - size.width, y: screen.maxY - size.height)
        scratchWindow.setFrame(NSRect(origin: origin, size: size), display: true)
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

    private static func item(with action: Selector, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.action == action { return item }
            if let submenu = item.submenu, let found = Self.item(with: action, in: submenu) { return found }
        }
        return nil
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

    /// Reads, from the same Notification Center the app posts to, whether notifications are allowed and which it has.
    private func readNotifications() {
        Task { [weak self] in
            let allowed = await Self.authorization()
            let delivered = await Self.deliveredTexts()
            self?.notificationFacts = ["authorization": allowed, "delivered": delivered]
        }
    }

    private nonisolated static func authorization() async -> Int {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus.rawValue)
            }
        }
    }

    private nonisolated static func deliveredTexts() async -> [String] {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                continuation.resume(
                    returning: notifications.map { "\($0.request.content.title) | \($0.request.content.body)" }
                )
            }
        }
    }
}
