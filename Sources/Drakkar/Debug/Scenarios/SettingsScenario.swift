#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The Settings window: ⌘, opens it, the list holds its pages in groups a gap apart, each page shows under its own title; a switch flipped there is saved to `settings.json` at once and stays after the window closes; Keep this Mac awake reaches this Mac's host, and the line under it tells why the Mac is kept awake now; a build from source says to update it with git pull, its update switch grey.
enum SettingsScenario {
    /// The pages walked, as the list names them; Flows has a scenario of its own.
    static let pages = [
        "General", "Appearance", "Keymap", "Notifications", "Terminal", "Scratch", "Languages", "Agents",
        "Workspaces & Git",
    ]
    /// The list's groups, top to bottom, a gap between each two.
    static let groups = [
        ["General", "Appearance", "Keymap", "Notifications"],
        ["Terminal", "Scratch", "Files", "Languages"],
        ["Agents", "Flows", "Automations", "Connections"],
        ["Workspaces & Git"],
        ["Machines", "Devices", "Proxy"],
    ]
    /// General › CLOSING › Close pane.
    static let closePane = "Ask before closing a pane or tab with a running program"
    /// General › SLEEP.
    static let keepAwake = "Keep this Mac awake while its agents work"
    /// Under it on a Mac with a battery.
    static let onBattery = "On battery too"
    /// The line under them while no agent of this Mac works.
    static let nothingWorks = "Now: nothing works on this Mac."
    /// General › UPDATES.
    static let checkForUpdates = "Check for updates automatically"
    /// The line under it in a build from source, which a scenario runs: it is never updated.
    static let localBuild = "Drakkar 0.0.0 (local build) · update it with git pull"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Settings/",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift",
            "Sources/DrakkarUI/Settings/SettingsCatalog.swift",
            "Sources/DrakkarUI/Settings/SettingsWords.swift",
            "Sources/DrakkarUI/Settings/SettingsControls.swift",
            "Sources/DrakkarUI/Settings/SettingsMenu.swift",
            "Sources/DrakkarUI/Settings/SettingsKeymapPage.swift",
            "Sources/DrakkarUI/Settings/SettingsLanguagesPage.swift",
            "Sources/DrakkarUI/Settings/SettingsStatusBar.swift",
            "Sources/DrakkarUI/Settings/SettingsWorkspaces.swift",
            "Sources/DrakkarUI/Settings/SettingsNotificationsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsScratch.swift",
            "Sources/DrakkarState/App/LanguageServersStore.swift",
            "Sources/DrakkarState/App/AppUpdates.swift",
            "Sources/DrakkarState/App/ThisMacAwake.swift",
            "Sources/DrakkarMachineLink/SettingsAwake.swift",
            "Sources/DrakkarState/MachineScreens/AwakeNow.swift",
            "Sources/DrakkarHostDarwin/MacLidState.swift",
            "Sources/DrakkarHostDarwin/MacPowerSource.swift",
            "Sources/DrakkarModel/Power/",
            "Sources/DrakkarProtocol/Power/",
            "Sources/DrakkarHost/Power/",
        ),
        summary: "Settings: ⌘, lists the pages in groups and walks nine by their titles; a switch flipped is saved "
            + "and outlives the window; Keep this Mac awake reaches this Mac's host and tells why under it; a build "
            + "from source has no updates"
    ) { s in
        let repo = try await s.prepare("Make the repository shop") { try await s.disk.makeRepository("shop") }
        let projectWindow = try await s.openProject(repo)
        let settingsFile = s.root.url.appending(path: "support/settings.json")

        var settings: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: projectWindow)
        } expect: {
            settings = try s.ui.settingsWindow()
        }
        let window = try s.found(settings, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()

        try await s.step("Look at the list of pages") {
        } expect: {
            try requireGroups(in: window, s: s)
        }

        for (index, page) in pages.enumerated() {
            try await s.step("Click \(page) in the list") {
                try s.user.press(try s.ui.accessibleButton(page, in: window))
            } expect: {
                try s.ui.requireSettingsPage(page, in: window)
            }
            await s.shot("page-\(index + 1)", of: window)
        }

        try await s.step("Click General") {
            try s.user.press(try s.ui.accessibleButton("General", in: window))
        } expect: {
            try s.ui.requireSettingsPage("General", in: window)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleSwitch(closePane, in: window).isOn,
                true,
                "the Close pane switch"
            )
        }

        try await s.step("Click the Close pane switch") {
            try s.user.press(try s.ui.accessibleSwitch(closePane, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleSwitch(closePane, in: window).isOn,
                false,
                "the switch"
            )
            try ScenarioCheckFailure.requireEqual(
                try savedClosePane(settingsFile),
                false,
                "askBeforeClosingRunningPane in settings.json"
            )
            try s.check(!s.app.store.settings.askBeforeClosingRunningPane, "the app asking no more", got: "still asks")
        }
        await s.shot("switched-off", of: window)

        try await s.step("Look at SLEEP: nothing works on this Mac") {
        } expect: {
            try s.check(
                s.app.store.thisMacAwake.status?.enabled == true,
                "this Mac's host keeping it awake while its agents work",
                got: "\(String(describing: s.app.store.thisMacAwake.status))"
            )
            try s.check(s.ui.showsText(nothingWorks, in: window), "the line \(nothingWorks)", got: "none")
        }

        try await s.step("Click the Keep this Mac awake switch") {
            try s.user.press(try s.ui.accessibleSwitch(keepAwake, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleSwitch(keepAwake, in: window).isOn,
                false,
                "the switch"
            )
            try ScenarioCheckFailure.requireEqual(
                try saved("keepAwakeWhileWorking", in: settingsFile),
                false,
                "keepAwakeWhileWorking in settings.json"
            )
            try s.check(
                s.app.store.thisMacAwake.status?.enabled == false,
                "this Mac's host told the setting is off",
                got: "\(String(describing: s.app.store.thisMacAwake.status))"
            )
            try s.check(!s.ui.showsText(nothingWorks, in: window), "no line Now: …", got: "still shown")
        }

        try await s.step("Click the Keep this Mac awake switch again") {
            try s.user.press(try s.ui.accessibleSwitch(keepAwake, in: window))
        } expect: {
            try s.check(
                s.app.store.thisMacAwake.status?.enabled == true,
                "this Mac's host told the setting is on",
                got: "\(String(describing: s.app.store.thisMacAwake.status))"
            )
            try s.check(s.ui.showsText(nothingWorks, in: window), "the line \(nothingWorks)", got: "none")
        }

        if s.app.store.thisMacAwake.status?.power?.hasBattery == true {
            try await s.step("Click the On battery too switch") {
                try s.user.press(try s.ui.accessibleSwitch(onBattery, in: window))
            } expect: {
                let saved = try saved("keepAwakeOnBattery", in: settingsFile)
                try ScenarioCheckFailure.requireEqual(saved, false, "keepAwakeOnBattery in settings.json")
                try ScenarioCheckFailure.requireEqual(
                    s.app.store.thisMacAwake.status?.onBattery,
                    false,
                    "On battery too as this Mac's host has it"
                )
            }
        }

        try await s.step("Look at UPDATES: a build from source") {
        } expect: {
            try s.check(s.ui.showsText(localBuild, in: window), "the line \(localBuild)", got: "none")
            try s.check(
                try !s.ui.accessibleSwitch(checkForUpdates, in: window).isEnabled,
                "the switch \(checkForUpdates) grey",
                got: "enabled"
            )
        }
        await s.shot("updates", of: window)

        try await s.step("Press ⇧⌘W (Close Window)") {
            try s.user.press("W", .command, in: window)
        } expect: {
            try s.check(!window.isVisible, "the Settings window closed", got: "still open")
            try ScenarioCheckFailure.requireEqual(
                try savedClosePane(settingsFile),
                false,
                "askBeforeClosingRunningPane in settings.json"
            )
        }

        try await s.step("Press ⌘, again") {
            try s.user.press(",", .command, in: projectWindow)
        } expect: {
            let again = try s.ui.settingsWindow()
            try s.ui.requireSettingsPage("General", in: again)
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleSwitch(closePane, in: again).isOn,
                false,
                "the switch"
            )
        }
        await s.shot("reopened", of: try s.ui.settingsWindow())
    }

    /// Fails unless the list holds ``groups`` in order, 2 between the pages of a group and 12 between groups.
    private static func requireGroups(in window: NSWindow, s: ScenarioContext) throws {
        let titles = groups.flatMap(\.self)
        var items: [(name: String, frame: NSRect)] = []
        for element in s.ui.accessibleElements(in: window) where element.role == .button {
            guard let title = titles.first(where: element.reads), !items.contains(where: { $0.name == title }),
                let frame = element.object.accessibilityFrame?()
            else { continue }
            items.append((title, frame))
        }
        try ScenarioCheckFailure.requireEqual(items.map(\.name), titles, "the pages in the list")
        let first = Set(groups.dropFirst().compactMap(\.first))
        for (above, below) in zip(items, items.dropFirst()) {
            // Screen coordinates: the item above has the greater y.
            let gap = above.frame.minY - below.frame.maxY
            let wanted = first.contains(below.name) ? DesignTokens.Space.s12 : DesignTokens.Space.s2
            try s.check(
                abs(gap - wanted) < 1,
                "\(wanted) between \(above.name) and \(below.name)",
                got: "\(gap)"
            )
        }
    }

    /// `askBeforeClosingRunningPane` as `settings.json` holds it; `nil` when the file leaves it out.
    private static func savedClosePane(_ file: URL) throws -> Bool? {
        try saved("askBeforeClosingRunningPane", in: file)
    }

    /// The switch `key` as `settings.json` holds it; `nil` when the file leaves it out.
    private static func saved(_ key: String, in file: URL) throws -> Bool? {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return object?[key] as? Bool
    }
}

extension AccessibleElement {
    /// Whether a switch or checkbox is on, from the value VoiceOver reads (`on`, `1`); `nil` for no value.
    var isOn: Bool? {
        switch value {
        case "on", "1": true
        case "off", "0": false
        default: nil
        }
    }
}

extension UIProbe {
    /// The switch of `window` whose sentence reads `text`: SwiftUI makes a toggling button a checkbox.
    func accessibleSwitch(_ text: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        let found = accessibleElements(in: window).first { $0.role == .checkBox && $0.reads(text) }
        guard let found else {
            throw ScenarioCheckFailure(expected: "a switch “\(text)”", actual: buttonSummary(in: window))
        }
        return found
    }

    /// The Settings window, while it is on screen.
    func settingsWindow() throws(ScenarioCheckFailure) -> NSWindow {
        let window = NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController }
        guard let window else {
            let titles = NSApp.windows.filter(\.isVisible).map(\.title)
            throw ScenarioCheckFailure(
                expected: "the Settings window",
                actual: "windows: \(titles.joined(separator: ", "))"
            )
        }
        return window
    }

    /// Fails unless `window` shows the Settings page `title`: its item chosen in the list and its title
    /// over the page.
    func requireSettingsPage(_ title: String, in window: NSWindow) throws(ScenarioCheckFailure) {
        let item = try accessibleButton(title, in: window)
        try ScenarioCheckFailure.require(
            item.object.isAccessibilitySelected?() == true,
            "\(title) chosen in the list",
            got: "not chosen"
        )
        let headings = accessibleElements(in: window).filter { $0.role == .staticText && $0.name == title }
        try ScenarioCheckFailure.require(!headings.isEmpty, "the title “\(title)” over the page", got: "none")
    }
}
#endif
