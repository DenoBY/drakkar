#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The menu at the pointer of Settings › Connections, the first one after the page opens from the page list, takes a
/// mouse click on its item: the click goes to the item, not to the row under it.
enum SettingsMenuClickScenario {
    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsMenu.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionFolders.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionDrag.swift",
            "Sources/DrakkarUI/Settings/ConnectionsPagePointer.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowParts.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift"
        ),
        summary:
            "Settings › Connections opened with a click in the page list: right after it, a click on Add connection… "
            + "of a folder's menu opens Add connection, and a click on Remove from folder of a row's menu moves the "
            + "row out; the click reaches the menu, not the row under it"
    ) { s in
        let connections = s.app.store.connections
        try await s.prepare("The list holds the folders primrose and xyz, three servers in each") {
            let names = ["primrose.landing", "primrose.app", "primrose.api", "xyz.server1", "xyz.server2", "xyz.mysql"]
            let key = SSHServer.Key.file("~/.ssh/id_rsa")
            try await ConnectionsSettingsScenario.writePastTheStore(
                names.map { Connection(name: $0, kind: .ssh(SSHServer(host: "10.0.0.1", user: "deploy", key: key))) },
                s: s
            )
        }
        let settings = try await openSettings(s)
        try await showPage("Connections", s, in: settings)

        try await s.step("Right-click the folder primrose") {
            try rightClick(try rowMenu("primrose", s, in: settings), s)
        } expect: {
            _ = try shown("Add connection…", s, in: settings)
        }
        await s.shot("folder-menu", of: settings)
        try await s.step("Click Add connection…") {
            try click(try shown("Add connection…", s, in: settings), s, in: settings)
        } expect: {
            _ = try s.ui.requireDialog("Add connection", in: settings)
        }
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.button("Cancel", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Add connection", in: settings) == nil, "the dialog closed", got: "still up")
        }

        try await showPage("General", s, in: settings)
        try await showPage("Connections", s, in: settings)
        try await s.step("Right-click primrose.landing") {
            try rightClick(try rowMenu("primrose.landing", s, in: settings), s)
        } expect: {
            _ = try shown("Remove from folder", s, in: settings)
        }
        try await s.step("Click Remove from folder") {
            try click(try shown("Remove from folder", s, in: settings), s, in: settings)
        } expect: {
            try s.check(connections.entry(named: "landing") != nil, "landing outside folders", got: "in primrose")
        }
    }

    private static func openSettings(_ s: ScenarioContext) async throws -> NSWindow {
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        s.ui.exposeSwiftUIAccessibility()
        var shownWindow: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            let window = try s.ui.settingsWindow()
            // Until the window settles, its elements still say where it opened.
            _ = try shown("Connections", s, in: window)
            shownWindow = window
        }
        return try s.found(shownWindow, "the Settings window")
    }

    private static func showPage(_ title: String, _ s: ScenarioContext, in window: NSWindow) async throws {
        try await s.step("Click \(title) in the page list") {
            try click(try shown(title, s, in: window), s, in: window)
        } expect: {
            try s.ui.requireSettingsPage(title, in: window)
        }
    }

    /// The button `name`, whole in the window.
    private static func shown(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> AccessibleElement {
        let button = try s.ui.accessibleButton(name, in: window)
        let frame = try s.found(button.object.accessibilityFrame?(), "the frame of \(name)")
        try s.check(window.frame.contains(frame), "\(name) in the window", got: "at \(NSStringFromRect(frame))")
        return button
    }

    private static func click(_ element: AccessibleElement, _ s: ScenarioContext, in window: NSWindow) throws {
        let frame = try s.found(element.object.accessibilityFrame?(), "the frame of \(element.name)")
        try s.user.postClick(at: window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), in: window)
    }

    /// How far from a row's start the user right-clicks it.
    private static let pointerInset: CGFloat = 40

    /// Right-clicks the row under `area` near its start.
    private static func rightClick(_ area: FlowRowMenuView, _ s: ScenarioContext) throws {
        let window = try s.found(area.window, "the window of \(area.label)")
        let point = area.convert(NSPoint(x: pointerInset, y: area.bounds.midY), to: nil)
        try s.user.postClick(at: point, right: true, in: window)
    }

    private static func rowMenu(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> FlowRowMenuView {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? FlowRowMenuView }.first { $0.label == "Menu for \(name)" },
            "the row of \(name)"
        )
    }
}
#endif
