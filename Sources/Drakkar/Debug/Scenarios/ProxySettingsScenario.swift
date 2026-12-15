#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Proxy as a user sets the agents' proxy up: This Mac on None, Custom shows the fields, a SOCKS address is
/// refused under its field with Check grey, an HTTP one saved by ↵ goes to `settings.json` and to This Mac's row; on
/// the next launch a server of the list, which does not answer, is on Same as This Mac with This Mac's proxy named,
/// takes a proxy of its own into `machines.json`, Settings › Machines shows it in the server's Proxy row, and Change…
/// there opens Settings › Proxy on that server.
enum ProxySettingsScenario {
    /// The server of the second launch: kept in the list, never reached.
    static let server = "dev-9"
    static let socks = "socks5://proxy.example.com:1080"
    static let macProxy = "http://proxy.example.com:3128"
    static let serverProxy = "http://10.1.0.5:3128"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsProxyPage.swift",
            "Sources/DrakkarUI/Settings/ProxySource.swift",
            "Sources/DrakkarState/Machines/AgentProxyStore.swift",
            "Sources/DrakkarCore/Settings/ProxySettings.swift",
            "Sources/DrakkarModel/Agents/AgentProxy.swift",
            "Sources/DrakkarModel/Agents/AgentProxySetting.swift",
            "Sources/DrakkarUI/Settings/SettingsMachinesPage.swift",
            "Sources/DrakkarUI/Machines/MachineDetail.swift",
            "Sources/DrakkarState/App/AppStore+Quit.swift",
            "Sources/DrakkarModel/Concurrency/ServiceGroup.swift",
        ),
        summary: "Settings › Proxy: This Mac from None to Custom, a SOCKS address refused, an HTTP one saved; on the "
            + "next launch an offline server from Same as This Mac to its own proxy, shown in Settings › Machines, "
            + "whose Change… comes back to it",
        launches: 2
    ) { s in
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await thisMac(s)
        default: try await aServer(s)
        }
    }

    // MARK: - First launch

    private static func thisMac(_ s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make the repository shop") { try await s.disk.makeRepository("shop") }
        let projectWindow = try await s.openProject(repo)
        let store = try s.found(s.app.store.agentProxy, "the agents' proxy")
        let window = try await openProxyPage(from: projectWindow, s: s)

        try await s.step("Look at This Mac") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.mac.mode, .none, "This Mac's mode without a proxy anywhere")
            try s.check(
                s.ui.showsText("Drakkar sets no proxy: agents use their own settings and environment.", in: window),
                "the hint of None",
                got: "none"
            )
            try s.check(field("Address", s, in: window) == nil, "no fields on None", got: "the Address field")
        }
        await s.shot("mac-none", of: window)

        try await s.step("Click Custom") {
            try s.user.press(try s.ui.accessibleButton("Custom", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.mac.mode, .custom, "This Mac's mode")
            _ = try s.found(field("Address", s, in: window), "the Address field")
            let hint = "Overrides the proxy in the agents’ own settings."
            try s.check(s.ui.showsText(hint, in: window), "its hint", got: "none")
        }

        try await s.step("Type a SOCKS address") {
            try type(socks, into: "Address", s, in: window)
        } expect: {
            try s.check(
                s.ui.showsText("Only HTTP and HTTPS proxies are supported.", in: window),
                "why under the field",
                got: "none"
            )
            try s.check(!checkIsLink(s, in: window), "Check grey", got: "a link")
        }
        await s.shot("socks", of: window)

        try await s.step("Type an HTTP address and press ↵") {
            try type(macProxy + "\n", into: "Address", s, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.mac.fields.address, macProxy, "This Mac's address")
            try ScenarioCheckFailure.requireEqual(
                s.app.store.settings.agentProxy?.fields.address,
                macProxy,
                "the address in the settings"
            )
            let file = try String(contentsOf: s.root.url.appending(path: "support/settings.json"), encoding: .utf8)
            try s.check(file.contains("proxy.example.com:3128"), "the address in settings.json", got: file)
            let refused = "Only HTTP and HTTPS proxies are supported."
            try s.check(!s.ui.showsText(refused, in: window), "no error", got: "still")
            try s.check(checkIsLink(s, in: window), "Check a link", got: "grey")
            let line = rowLines("This Mac", s, in: window)
            try s.check(
                line.contains("Custom · proxy.example.com:3128"),
                "This Mac's row on Custom with the address",
                got: "\(line)"
            )
        }
        await s.shot("mac-custom", of: window)

        try await s.prepare("Put \(server) in the machine list for the next launch, as Connect a server left it") {
            try addServer(s)
        }
        try await s.quitForNextLaunch(from: projectWindow)
    }

    // MARK: - Second launch

    private static func aServer(_ s: ScenarioContext) async throws {
        let repo = s.disk.repos.appending(path: "shop", directoryHint: .isDirectory)
        var projectWindow: NSWindow?
        try await s.step("Look at shop opened again", within: .seconds(30)) {
        } expect: {
            projectWindow = try s.ui.projectWindow(of: repo)
        }
        let store = try s.found(s.app.store.agentProxy, "the agents' proxy")
        let window = try await openProxyPage(from: try s.found(projectWindow, "shop's window"), s: s)

        try await s.step("Click \(server) in the list", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton(server, in: window))
        } expect: {
            try s.check(
                s.ui.showsText("Same as This Mac · Custom: \(macProxy)", in: window),
                "where Same as This Mac takes its proxy",
                got: "none"
            )
            try s.check(
                s.ui.showsText(startingWith: "\(server) is ", in: window),
                "why Check is grey: \(server) does not answer",
                got: "none"
            )
        }
        await s.shot("server-same", of: window)

        try await s.step("Click Custom") {
            try s.user.press(try s.ui.accessibleButton("Custom", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.setting(ofServer: server).mode, .custom, "\(server)'s mode")
            _ = try s.found(field("Address", s, in: window), "the Address field")
        }

        try await s.step("Type \(server)'s own address and press ↵") {
            try type(serverProxy + "\n", into: "Address", s, in: window)
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers.first { $0.name == server }
            try ScenarioCheckFailure.requireEqual(saved?.proxy?.mode, .custom, "\(server)'s mode in machines.json")
            try ScenarioCheckFailure.requireEqual(
                saved?.proxy?.fields.address,
                serverProxy,
                "\(server)'s address in machines.json"
            )
            let line = rowLines(server, s, in: window)
            try s.check(line.contains("Custom · 10.1.0.5:3128"), "\(server)'s row on its own proxy", got: "\(line)")
        }
        await s.shot("server-custom", of: window)

        try await s.step("Click Machines") {
            try s.user.press(try s.ui.accessibleButton("Machines", in: window))
        } expect: {
            try s.ui.requireSettingsPage("Machines", in: window)
        }
        try await s.step("Click \(server) in Machines") {
            try s.user.press(try s.ui.accessibleButton(server, in: window))
        } expect: {
            let row = "Custom · \(serverProxy)"
            try s.check(s.ui.showsText(startingWith: row, in: window), "the Proxy row", got: "none")
            try s.check(
                s.ui.showsText("Checked when \(server) is back", in: window),
                "its check waiting for \(server)",
                got: "none"
            )
        }
        await s.shot("machines-proxy-row", of: window)

        try await s.step("Click Change… of the Proxy row") {
            try s.user.press(try s.ui.accessibleButton("Change…", in: window))
        } expect: {
            try s.ui.requireSettingsPage("Proxy", in: window)
            let address = try s.found(field("Address", s, in: window), "\(server)'s fields")
            try ScenarioCheckFailure.requireEqual(address.stringValue, serverProxy, "the Address field of \(server)")
        }
    }

    // MARK: - Parts

    /// Opens Settings with ⌘, and picks Proxy in its list.
    private static func openProxyPage(from projectWindow: NSWindow, s: ScenarioContext) async throws -> NSWindow {
        var settings: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: projectWindow)
        } expect: {
            settings = try s.ui.settingsWindow()
        }
        let window = try s.found(settings, "the Settings window")
        s.ui.exposeSwiftUIAccessibility()
        try await s.step("Click Proxy in the list") {
            try s.user.press(try s.ui.accessibleButton("Proxy", in: window))
        } expect: {
            try s.ui.requireSettingsPage("Proxy", in: window)
            let lead = "The proxy agents start with"
            try s.check(s.ui.showsText(startingWith: lead, in: window), "the lead", got: "none")
        }
        return window
    }

    /// The field of the proxy named `label`: SwiftUI names its text field by the label it is given.
    static func field(_ label: String, _ s: ScenarioContext, in window: NSWindow) -> NSTextField? {
        s.ui.views(in: window).compactMap { $0 as? NSTextField }.first { field in
            field.isEditable && field.accessibilityLabel() == label
        }
    }

    /// Puts the keyboard in the field `label` and types `text` over what it holds.
    static func type(_ text: String, into label: String, _ s: ScenarioContext, in window: NSWindow) throws {
        let field = try s.found(field(label, s, in: window), "the \(label) field")
        try s.user.focus(field)
        field.currentEditor()?.selectAll(nil)
        s.user.type(text, in: window)
    }

    /// The second lines of the rows of the list named `name`.
    private static func rowLines(_ name: String, _ s: ScenarioContext, in window: NSWindow) -> [String] {
        s.ui.accessibleButtons(name, in: window).compactMap(\.value)
    }

    /// Whether Check is a link to click, rather than grey text.
    private static func checkIsLink(_ s: ScenarioContext, in window: NSWindow) -> Bool {
        s.ui.accessibleButtons("Check", in: window).contains { $0.isEnabled }
            && !s.ui.accessibleElements(in: window).contains { $0.role == .staticText && $0.name == "Check" }
    }

    /// Adds the server to `machines.json` as a setup that never reached it leaves it: the next launch lists it.
    private static func addServer(_ s: ScenarioContext) throws {
        let file = s.root.url.appending(path: "support/machines.json")
        var list = try SavedMachines.read(in: s.root)
        if list.client.isEmpty { list = MachineList() }
        // Port 9 of this Mac: nothing answers, so the server stays offline.
        list.servers.append(SavedServer(name: server, address: "deploy@127.0.0.1", port: 9, setupFinished: true))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(list).write(to: file)
    }
}
#endif
