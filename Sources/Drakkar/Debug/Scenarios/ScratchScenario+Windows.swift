import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

extension ScratchScenario {
    /// The window stays when the last project window closes and Welcome comes, and when Welcome goes too: ⌘J works
    /// from Welcome and with no other window, the Dock brings Welcome back, and the next project finds the same agent.
    static func lastWindowClosed(_ run: ScratchRun) async throws {
        let (s, window, scratchWindow) = (run.s, run.window, run.scratchWindow)
        let agent = try run.agent()
        let root = run.project.project.root
        let process = try s.found(try s.ui.terminal(of: agent).foregroundProcessID, "the agent's process")
        let requireSameAgent = {
            try s.check(run.scratch.pane === agent, "the same agent", got: "another")
            try s.check(s.disk.isRunning(process), "its process alive", got: "gone")
        }

        var shown: NSWindow?
        try await s.step("Press ⇧⌘W (Close Window) in the project: Welcome comes, the window stays") {
            try s.user.press("W", .command, in: window)
        } expect: {
            try s.check(!window.isVisible, "the project window closed", got: "open")
            try s.check(s.app.store.windows.isEmpty, "no project window", got: "\(s.app.store.windows.count)")
            shown = try s.found(welcomeWindow, "the Welcome window")
            try run.requireShown()
            try requireSameAgent()
            try s.requireTyping(into: agent, in: scratchWindow)
        }
        let welcome = try s.found(shown, "the Welcome window")
        await s.shot("welcome", of: welcome)
        await s.shot("beside-welcome", of: scratchWindow)
        try await run.requireLightsInPlace(
            of: welcome,
            name: "Welcome",
            barHeight: DesignTokens.Size.titlebar,
            inset: Metrics.trafficLightInset
        )

        try await s.step("Type in the window: the agent answers") {
            s.user.type("after-last-project\n", in: scratchWindow)
        } expect: {
            try requireAnswer(after: "after-last-project", in: agent, s: s)
        }

        try await s.step("Press ⌘W in the window: it hides, Welcome stays") {
            try s.user.press("w", .command, in: scratchWindow)
        } expect: {
            try run.requireGone()
            try s.check(welcome.isVisible, "Welcome on screen", got: "closed")
            try requireSameAgent()
        }

        try await s.step("Press ⌘J on Welcome: the window comes back with the same agent") {
            try s.user.press("j", .command, in: welcome)
        } expect: {
            try run.requireShown()
            try requireSameAgent()
            try s.requireTyping(into: agent, in: scratchWindow)
        }

        try await s.step("Press ⇧⌘W (Close Window) on Welcome: the window stays alone") {
            try s.user.press("W", .command, in: welcome)
        } expect: {
            try s.check(welcomeWindow == nil, "Welcome closed", got: "open")
            try run.requireShown()
            try requireSameAgent()
        }
        try await questionOverTheWindowAlone(run)

        try await run.windowHasKeyboard(true)
        try await s.step("Press ⌘J with no other window: it hides") {
            try s.user.press("j", .command, in: scratchWindow)
        } expect: {
            try run.requireGone()
            try requireSameAgent()
        }
        try await s.step("Choose View › Scratch with no window at all: the window comes back") {
            try s.user.choose("View", ScratchStore.name, in: scratchWindow)
        } expect: {
            try run.requireShown()
            try requireSameAgent()
        }

        try await s.step("Click Drakkar in the Dock: Welcome comes, the window stays") {
            _ = s.app.delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        } expect: {
            _ = try s.found(welcomeWindow, "the Welcome window")
            try run.requireShown()
        }

        let next = try await s.openProject(root)
        try await s.step("Look at the new project window: the icon lit, the same agent") {
        } expect: {
            try run.requireOpen(railIn: next)
            try requireSameAgent()
        }
        try await s.step("Type in the window: the agent answers") {
            s.user.type("after-new-project\n", in: scratchWindow)
        } expect: {
            try requireAnswer(after: "after-new-project", in: agent, s: s)
        }
        await s.shot("after-new-project", of: scratchWindow)
    }

    /// With no other window, a question about the whole app comes over the window; at its smallest the card and its
    /// buttons fit and the body scrolls.
    private static func questionOverTheWindowAlone(_ run: ScratchRun) async throws {
        let (s, scratchWindow) = (run.s, run.scratchWindow)
        let agent = try run.agent()
        let frame = scratchWindow.frame
        try await s.useSmallestWindow(scratchWindow)
        try await s.prepare("The agent gets a task") {
            run.send(.userPromptSubmit, from: agent)
        }
        // The quit waits in a run loop of AppKit's own until it is answered: the press goes from the run loop.
        var quitPress: (any Error)?
        try await s.step("Press ⌘Q: Quit Drakkar? over the window") {
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    do { try s.user.press("q", .command, in: scratchWindow) } catch { quitPress = error }
                }
            }
        } expect: {
            if let quitPress { throw quitPress }
            let dialog = try s.ui.requireDialog(QuitBusyScenario.question, in: scratchWindow)
            try s.ui.requireDialogFits(dialog, in: scratchWindow)
        }
        await s.shot("quit-over-smallest", of: scratchWindow)
        try await dontAskAgainIsReachable(run)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog(QuitBusyScenario.question, in: scratchWindow)
            try s.user.press(try s.ui.button("Cancel", in: scratchWindow, inside: dialog))
        } expect: {
            let open = s.ui.dialog(QuitBusyScenario.question, in: scratchWindow) != nil
            try s.check(!open, "the question closed", got: "open")
            let asks = s.app.store.settings.askBeforeQuitWhileWorking
            try s.check(asks, "Cancel keeps asking before a quit", got: "the box was kept")
            try s.requireTyping(into: agent, in: scratchWindow)
        }
        try await s.prepare("The agent ends its turn; the user makes the window large again") {
            run.send(.stop, from: agent)
            scratchWindow.setFrame(frame, display: true)
        }
    }

    /// The wheel brings "Don't ask again" whole in a body taller than the smallest window leaves it, and a press takes.
    ///
    /// Cancel, right after this step, must then keep asking.
    private static func dontAskAgainIsReachable(_ run: ScratchRun) async throws {
        let (s, scratchWindow) = (run.s, run.scratchWindow)
        func dontAsk() throws -> Checkbox {
            let dialog = try s.ui.requireDialog(QuitBusyScenario.question, in: scratchWindow)
            let boxes = UIProbe.subtree(dialog).compactMap { $0 as? Checkbox }
            return try s.found(boxes.first, "“Don't ask again” in the question")
        }
        try await s.step("Scroll the body of the question with the wheel: “Don't ask again” whole") {
            let body = try s.found(try dontAsk().enclosingScrollView, "the question's body")
            try s.user.scrollWheel(over: body, lines: -10)
        } expect: {
            try UIProbe.requireWhole(try dontAsk(), "“Don't ask again”")
        }
        await s.shot("quit-over-smallest-scrolled", of: scratchWindow)
        try await s.step("Click “Don't ask again”") {
            try s.user.press(try dontAsk())
        } expect: {
            try s.check(try dontAsk().isOn, "the box on", got: "off")
        }
    }

    /// The Welcome window while it is on screen.
    private static var welcomeWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController }
    }

    /// Fails unless the stand-in answered below the line that holds `text`.
    private static func requireAnswer(after text: String, in agent: PaneModel, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: agent)
        try s.check(screen.contains(text), "what was typed on its screen", got: s.tail(screen))
        let after = screen.components(separatedBy: text).last ?? ""
        try s.check(after.contains(FakeClaude.reply), "“\(FakeClaude.reply)” after it", got: s.tail(screen))
    }
}
