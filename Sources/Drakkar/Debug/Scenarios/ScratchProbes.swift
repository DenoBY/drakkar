import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A run of the `scratch` scenario: the project window the panel opens over and the project's own agent.
struct ScratchRun {
    let s: ScenarioContext
    let window: NSWindow
    let project: ProjectStore
    /// The agent of the project's tab, which must never get what is typed in the panel.
    let projectAgent: PaneModel

    var scratch: ScratchStore { s.app.store.scratch }

    /// Opens the project with a claude tab, Drakkar in front and that claude at rest.
    static func start(_ s: ScenarioContext) async throws -> ScratchRun {
        let repo = try await s.prepare("Make the repository shop on main, with a session in Sessions") {
            let repo = try await s.disk.makeRepository("shop")
            try ScratchScenario.writeTranscript(session: UUID().uuidString.lowercased(), in: repo, s: s)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var agent: PaneModel?
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.requireTyping(into: pane, in: window)
            agent = pane
        }
        let projectAgent = try s.found(agent, "the claude pane")
        let run = ScratchRun(s: s, window: window, project: project, projectAgent: projectAgent)
        try await s.prepare("Drakkar is in front, its window key, the project's claude at rest") {
            s.app.store.isActive = true
            s.app.store.keyWindowID = s.app.store.window(of: project)?.id
            run.send(.sessionStart, from: run.projectAgent)
        }
        return run
    }

    /// Hands the app an event of the agent of `pane` as the hook server does: the stand-in sends none.
    func send(_ name: ClaudeHookEvent.Name, from pane: PaneModel, tool: String? = nil) {
        s.app.store.handle(
            ClaudeHookEvent(
                name: name,
                sessionID: pane.sessionID ?? "session",
                agentID: pane.agentID,
                toolName: tool
            )
        )
    }

    // MARK: - The panel

    /// The panel on screen in `window`.
    func panel(in window: NSWindow? = nil) throws -> NSView {
        let window = window ?? self.window
        let panel = s.ui.views(in: window).first {
            $0.accessibilityRole() == .group && $0.accessibilityLabel() == ScratchStore.name
        }
        return try s.found(panel, "the Scratch panel on screen", got: s.ui.summary(of: window))
    }

    /// Fails unless the panel is on screen in `window`, its rail icon lit and without a dot.
    func requireOpen(in window: NSWindow? = nil) throws {
        let window = window ?? self.window
        _ = try panel(in: window)
        let icon = try s.ui.railButton(ScratchStore.name, in: window)
        try s.check(icon.isAccessibilitySelected(), "the Scratch icon lit", got: "not lit")
        try ScenarioCheckFailure.requireEqual(try s.ui.railDot(of: ScratchStore.name, in: window), .hidden, "its dot")
    }

    /// Fails unless the panel is hidden everywhere and off the screen of `window`, its rail icon not lit.
    func requireHidden(in window: NSWindow? = nil) throws {
        let window = window ?? self.window
        try ScenarioCheckFailure.requireEqual(scratch.windowID, nil, "the window that shows the panel")
        try s.check((try? panel(in: window)) == nil, "the panel off the screen", got: "on screen")
        let icon = try s.ui.railButton(ScratchStore.name, in: window)
        try s.check(!icon.isAccessibilitySelected(), "the Scratch icon not lit", got: "lit")
    }

    /// The panel's agent once the stand-in printed its banner in its terminal.
    func agent() throws -> PaneModel {
        let pane = try s.found(scratch.pane, "the Scratch agent")
        let screen = try s.ui.screen(of: pane)
        try s.check(screen.contains(FakeClaude.banner), "“\(FakeClaude.banner)” in its terminal", got: s.tail(screen))
        return pane
    }

    /// The header's − button.
    func hideButton(in window: NSWindow? = nil) throws -> ChromeButton {
        let inside = UIProbe.subtree(try panel(in: window)).compactMap { $0 as? ChromeButton }
        let hide = inside.first { $0.accessibilityLabel() == "Hide \(ScratchStore.name)" }
        return try s.found(hide, "the − of the panel")
    }

    /// The header's New button.
    func newButton(in window: NSWindow? = nil) throws -> ChromeButton {
        try s.ui.button("New", in: window ?? self.window, inside: try panel(in: window))
    }

    /// The header's list of sessions.
    func historyButton(in window: NSWindow? = nil) throws -> ScratchHistoryButton {
        let inside = UIProbe.subtree(try panel(in: window)).compactMap { $0 as? ScratchHistoryButton }
        return try s.found(inside.first, "the list of sessions in the panel's header")
    }

    /// Fails unless the header tells `word` next to a dot of `dot`.
    func requireStatus(_ word: String, _ dot: DotStyle, in window: NSWindow? = nil) throws {
        let panel = try panel(in: window)
        _ = try s.ui.label(word, in: window ?? self.window, inside: panel)
        let dots = UIProbe.subtree(panel).compactMap { $0 as? StatusDotView }
        try ScenarioCheckFailure.requireEqual(dots.first?.style, dot, "the dot next to “\(word)”")
    }

    /// The panel's frame in the coordinates of the window's content, y down, without its resize strips.
    func cardFrame(in window: NSWindow? = nil) throws -> NSRect {
        let window = window ?? self.window
        let panel = try panel(in: window)
        let frame = panel.convert(panel.bounds, to: nil)
        let height = window.contentLayoutRect.maxY
        let top = height - frame.maxY
        return NSRect(x: frame.minX, y: top, width: frame.width, height: frame.height)
            .insetBy(dx: Self.gripOverhang, dy: Self.gripOverhang)
    }

    /// How far the panel's frame reaches past its card, for its resize strips.
    static let gripOverhang: CGFloat = 3

    /// Hands `window` a key equivalent as the keyboard does, before the menu bar.
    ///
    /// - Returns: True when a view took it, so the menu bar would never see it.
    func keyEquivalentTaken(_ key: String, keyCode: UInt16) throws -> Bool {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: keyCode
        )
        return window.performKeyEquivalent(with: try s.found(event, "a key event for ⌘\(key)"))
    }

    /// What the stand-in wrote with `args <file>`; a failure until it is there.
    func arguments(in file: URL) throws -> [String] {
        let text = try? String(contentsOf: file, encoding: .utf8)
        let found = try s.found(text, "\(file.lastPathComponent) written by the agent")
        return found.split(separator: "\n").map(String.init)
    }

    /// The file after `--settings` in the agent's arguments.
    func settingsFile(in arguments: [String]) -> URL? {
        guard let index = arguments.firstIndex(of: "--settings"), index + 1 < arguments.count else { return nil }
        return URL(filePath: arguments[index + 1])
    }
}

extension NSRect {
    /// The middle of the rect.
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

extension UserInput {
    /// Sends a mouse event at `point` through `window` as AppKit delivers a real one, past what the window hears
    /// before its views do; unlike ``click(at:modifiers:in:)``, which hands it straight to the view.
    ///
    /// A left press of an app that is not active may stop at bringing the window forward: only what the window
    /// hears first is sure to run.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the event cannot be made.
    func sendPress(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        guard
            let event = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        else { throw ScenarioCheckFailure(expected: "a \(type) event", actual: "none") }
        window.sendEvent(event)
    }
}
