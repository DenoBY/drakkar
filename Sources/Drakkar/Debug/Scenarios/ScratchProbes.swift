#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// A run of the `scratch` scenario: the Scratch window, the project window beside it and the project's own agent.
struct ScratchRun {
    let s: ScenarioContext
    /// The project window.
    let window: NSWindow
    /// The Scratch window, hidden or not.
    let scratchWindow: NSWindow
    let project: ProjectStore
    /// The agent of the project's tab, which must never get what is typed in Scratch.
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
        let scratchWindow = NSApp.windows.first { $0.windowController is ScratchWindowController }
        let run = ScratchRun(
            s: s,
            window: window,
            scratchWindow: try s.found(scratchWindow, "the Scratch window"),
            project: project,
            projectAgent: projectAgent
        )
        try await s.prepare("Drakkar is in front, its window key, the project's claude at rest") {
            s.app.store.appWindows.isActive = true
            s.app.store.appWindows.keyWindowID = s.app.store.appWindows.window(of: project)?.id
            // The user may change desktop during a run: it must not change whether Scratch is in sight.
            ScratchOnDesktop.standIn(for: s.app.store.scratch)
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

    /// Tells the store the Scratch window took the keyboard or lost it, as the window's delegate does: a window of a
    /// scenario never becomes key, so ⌘J would only ever ask for the keyboard.
    func windowHasKeyboard(_ hasKeyboard: Bool) async throws {
        try await s.prepare(hasKeyboard ? "The Scratch window has the keyboard" : "Another window has the keyboard") {
            scratch.windowKeyChanged(hasKeyboard)
        }
    }

    // MARK: - The window

    /// The Scratch window's content, on screen.
    func content() throws -> NSView {
        let content = s.ui.views(in: scratchWindow).first {
            $0.accessibilityRole() == .group && $0.accessibilityLabel() == ScratchStore.name
        }
        return try s.found(content, "the Scratch window's content on screen", got: s.ui.summary(of: scratchWindow))
    }

    /// Fails unless the Scratch window is on screen.
    func requireShown() throws {
        try s.check(scratch.isShown, "the window shown", got: "hidden")
        try s.check(scratchWindow.isVisible, "the window on screen", got: "off the screen")
        _ = try content()
    }

    /// Fails unless the Scratch window is off the screen.
    func requireGone() throws {
        try s.check(!scratch.isShown, "the window hidden", got: "shown")
        try s.check(!scratchWindow.isVisible, "the window off the screen", got: "on screen")
    }

    /// Waits for the Scratch window to come on screen or leave it, within one step of an action.
    func waitForWindow(onScreen: Bool) async throws {
        let failure = await ScenarioWait.until(within: ScenarioContext.stepLimit, every: .milliseconds(1)) {
            let state = scratchWindow.isVisible ? "on screen" : "off the screen"
            try s.check(scratchWindow.isVisible == onScreen, onScreen ? "on screen" : "off the screen", got: state)
        }
        if let failure { throw failure }
    }

    /// Fails unless the Scratch window is on screen, its rail icon in `railWindow` lit and without a dot.
    func requireOpen(railIn railWindow: NSWindow? = nil) throws {
        let railWindow = railWindow ?? window
        try requireShown()
        let icon = try s.ui.railButton(ScratchStore.name, in: railWindow)
        try s.check(icon.isAccessibilitySelected(), "the Scratch icon lit", got: "not lit")
        let dot = try s.ui.railDot(of: ScratchStore.name, in: railWindow)
        try ScenarioCheckFailure.requireEqual(dot, .hidden, "its dot")
    }

    /// Fails unless the Scratch window is off the screen, its rail icon in the project window not lit.
    func requireHidden() throws {
        try requireGone()
        let icon = try s.ui.railButton(ScratchStore.name, in: window)
        try s.check(!icon.isAccessibilitySelected(), "the Scratch icon not lit", got: "lit")
    }

    /// The window's agent once the stand-in printed its banner in its terminal.
    func agent() throws -> PaneModel {
        let pane = try s.found(scratch.pane, "the Scratch agent")
        let screen = try s.ui.screen(of: pane)
        try s.check(screen.contains(FakeClaude.banner), "“\(FakeClaude.banner)” in its terminal", got: s.tail(screen))
        return pane
    }

    /// The window's red button.
    func closeButton() throws -> NSButton {
        try s.found(scratchWindow.standardWindowButton(.closeButton), "the red button")
    }

    /// Clicks the window's red button; AppKit's window buttons answer no accessibility press.
    func clickRed() throws {
        try closeButton().performClick(nil)
    }

    /// The header's New button.
    func newButton() throws -> ChromeButton {
        try s.ui.button("New", in: scratchWindow, inside: try content())
    }

    /// The header's list of sessions.
    func historyButton() throws -> ScratchHistoryButton {
        let inside = UIProbe.subtree(try content()).compactMap { $0 as? ScratchHistoryButton }
        return try s.found(inside.first, "the list of sessions in the header")
    }

    /// Fails unless a click in the middle of each header control and of the terminal lands in that view.
    func requireClicksReachControls() throws {
        let terminal = try s.ui.terminal(of: try agent())
        let targets: [NSView] = [try newButton(), try historyButton(), terminal]
        for target in targets {
            let found = try s.user.viewAt(target.convert(target.bounds, to: nil).center, in: scratchWindow)
            let name = UIProbe.name(of: target)
            try s.check(found.isDescendant(of: target), "\(name) under a click", got: "\(type(of: found))")
        }
    }

    /// Fails unless the header's controls show whole and the list of sessions stays clear of New.
    func requireHeaderFits() throws {
        let controls: [NSView] = [try newButton(), try historyButton()]
        for control in controls { try UIProbe.requireWhole(control, UIProbe.name(of: control)) }
        let history = try historyButton().frame
        try s.check(history.maxX <= (try newButton().frame.minX), "the list clear of New", got: "over it")
    }

    /// Fails unless the header tells `word` next to a dot of `dot`.
    func requireStatus(_ word: String, _ dot: DotStyle) throws {
        let content = try content()
        try s.ui.statusDot(word, in: scratchWindow, inside: content)
        let dots = UIProbe.subtree(content).compactMap { $0 as? StatusDotView }
        try ScenarioCheckFailure.requireEqual(dots.first?.style, dot, "the dot next to “\(word)”")
    }

    /// Fails unless the window's content itself has the keyboard, as it does while it shows no terminal to type in.
    func requireKeyboardInContent() throws {
        let first = scratchWindow.firstResponder as? NSView
        let focus = s.ui.focus(in: scratchWindow)
        try s.check(first?.isDescendant(of: try content()) == true, "the keyboard in the content", got: focus)
        try s.check(!(first is TerminalView), "no terminal with the keyboard", got: focus)
    }

    /// Fails unless the Scratch window is at `frame` and that is the frame it keeps for the next launch.
    func requireFrame(_ frame: NSRect) throws {
        try ScenarioCheckFailure.requireEqual(scratchWindow.frame, frame, "the window's frame")
        let kept = try s.found(s.app.store.panels.scratchWindowFrame, "the frame kept for the next launch")
        try ScenarioCheckFailure.requireEqual(
            NSRect(x: kept.x, y: kept.y, width: kept.width, height: kept.height),
            frame,
            "the frame kept"
        )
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

    // MARK: - Window buttons

    /// Fails unless the three buttons of `window` stand in a title bar `barHeight` high, the first `inset` from the
    /// left edge, one spacing apart, and they keep there when the window changes size.
    func requireLightsInPlace(of window: NSWindow, name: String, barHeight: CGFloat, inset: CGFloat) async throws {
        try await s.step("Look at the buttons of \(name)") {
        } expect: {
            try requireLights(of: window, barHeight: barHeight, inset: inset)
        }
        let before = window.frame
        try await s.prepare("The user makes \(name) smaller") {
            window.setFrame(before.insetBy(dx: 10, dy: 10), display: true)
        }
        try await s.step("Look at the buttons of \(name) after the resize") {
        } expect: {
            try requireLights(of: window, barHeight: barHeight, inset: inset)
        }
        try await s.prepare("The user puts \(name) back") {
            window.setFrame(before, display: true)
        }
    }

    private func requireLights(of window: NSWindow, barHeight: CGFloat, inset: CGFloat) throws {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        // Window coordinates grow upwards.
        let middle = window.frame.height - barHeight / 2
        for (index, kind) in kinds.enumerated() {
            let button = try s.found(window.standardWindowButton(kind), "a window button")
            let frame = button.convert(button.bounds, to: nil)
            let across = inset + AppChromeMetrics.trafficLight / 2 + CGFloat(index) * Metrics.trafficLightSpacing
            try s.check(abs(frame.midY - middle) <= 1, "button \(index) centred at y \(middle)", got: "\(frame)")
            try s.check(abs(frame.midX - across) <= 1, "button \(index) centred at x \(across)", got: "\(frame)")
        }
    }
}

/// The Scratch window of a scenario: on the user's desktop whatever desktop is on screen; what holds it there is the
/// window's own.
final class ScratchOnDesktop: ScratchWindowDelegate {
    /// The stand-in in place: the store holds its window's delegate weakly.
    private static var current: ScratchOnDesktop?

    private weak var window: (any ScratchWindowDelegate)?

    private init(window: (any ScratchWindowDelegate)?) {
        self.window = window
    }

    /// Puts a stand-in in place of the window `scratch` has.
    static func standIn(for scratch: ScratchStore) {
        guard !(scratch.windowDelegate is ScratchOnDesktop) else { return }
        let standIn = ScratchOnDesktop(window: scratch.windowDelegate)
        current = standIn
        scratch.windowDelegate = standIn
    }

    var holdsWindow: Bool { window?.holdsWindow ?? false }
    var isOnActiveDesktop: Bool { true }
}

extension NSRect {
    /// The middle of the rect.
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}
#endif
