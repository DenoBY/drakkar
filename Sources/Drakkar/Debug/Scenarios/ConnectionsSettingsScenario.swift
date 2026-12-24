#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Connections: servers in the files from an earlier launch are asked nothing, the list has no status, a
/// card tests on Test connection and its result goes with the card; Add connection takes a pasted JSON, gives the reason
/// when it doesn't parse, tests what it holds and waits for the value of each `${NAME}`, which goes to Keychain and never
/// to the file; Add saves without a test; a failed last call shows in its card and its notice opens it; a change from
/// outside waits for Allow
/// with the editor read-only; the config editor shows every row of its lines wrapped in a narrow window; JSON typed in
/// the panel that doesn't parse stays there and the last valid config works;
/// Secret and SSH forms; a secret renamed in its card keeps its value; the eye of Change secret shows the typed value
/// and hides it, the keyboard staying in the field;
/// deleting a connection in use asks, and Undo brings it back; Import copies what the agent has;
/// a folder made from Add takes a kebab-case name, a connection from its row's menu into its name and collapses, a
/// taken or Drakkar's own name stays with the reason; a drag onto a folder's header files a row at its end, Esc cancels
/// a drag, a folder finds no place among the rows outside folders and dragged above another stays there; a connection
/// in a folder shows the folder before its name and in its tools; a move, a drag or a folder's delete that would clash
/// names is refused; a plain secret that an automation takes asks before a move gives it another env name, which its
/// panel shows; rows on one line, their environment's short name and binding at the right, `also` in a bound folder,
/// nothing for no one, the address on hover, on a list like the user's; a connection of a kind this Drakkar doesn't know
/// has no row and nothing said of it, and the next save writes it out of the file.
///
/// The scenario's Keychain is in memory, and every server address here refuses at once.
enum ConnectionsSettingsScenario {
    /// A port nothing listens on, so a check ends quickly without the network.
    static let refusingURL = "http://127.0.0.1:1/mcp"
    static let otherURL = "http://127.0.0.1:2/mcp"
    static let configJSON = """
        {
          "mcpServers": {
            "tracker": {
              "url": "\(refusingURL)",
              "headers": { "Authorization": "Bearer ${TRACKER_KEY}" }
            }
          }
        }
        """
    static let brokenJSON = configJSON.replacing("/mcp\",", with: "/mcp\"")
    static let typedValue = "typed-secret-value"
    static let automationName = "Morning logs"
    static let readOnlyHint = "Read-only here until you allow it."
    /// Servers written past the store, the first of them the first row.
    static let earlierServers = ["alpha", "bravo", "charlie"]

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/Drakkar/Debug/Scenarios/ConnectionsSettingsScenario+List.swift",
            "Sources/Drakkar/Debug/Scenarios/ConnectionsSettingsScenario+BoundTo.swift",
            "Sources/DrakkarUI/Settings/ConnectionsPage.swift",
            "Sources/DrakkarState/Automations/ConnectionsPageState.swift",
            "Sources/DrakkarUI/Settings/ConnectionsPagePointer.swift",
            "Sources/DrakkarUI/Settings/ConnectionsDialogs.swift",
            "Sources/DrakkarState/Automations/ConnectionDialogActions.swift",
            "Sources/DrakkarState/Automations/ConnectionAddForm.swift",
            "Sources/DrakkarState/Automations/ConnectionFormReading.swift",
            "Sources/DrakkarUI/Settings/ConnectionAddBody.swift",
            "Sources/DrakkarUI/Settings/ConnectionDialogParts.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionFolders.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionBinding.swift",
            "Sources/DrakkarUI/Components/ProjectChoiceMenu.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionDrag.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionPane.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionTest.swift",
            "Sources/DrakkarUI/Settings/SettingsConnectionEnvironment.swift",
            "Sources/DrakkarModel/Automations/ServerEnvironment.swift",
            "Sources/DrakkarModel/MCP/ConnectionFailure.swift",
            "Sources/DrakkarUI/Notices/NoticePresenter.swift",
            "Sources/DrakkarUI/Settings/SettingsAllowBox.swift",
            "Sources/DrakkarState/App/AllowRow.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowEditor.swift",
            "Sources/DrakkarState/Automations/ConnectionsApp.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore+Automations.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore+Bindings.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore+Folders.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore+Import.swift",
            "Sources/DrakkarState/Automations/ConnectionsStore+Values.swift",
            "Sources/DrakkarState/Automations/ConnectionCallLog.swift",
            "Sources/DrakkarState/Automations/ConnectionListings.swift",
            "Sources/DrakkarState/Automations/ConnectionTester.swift",
            "Sources/DrakkarState/Automations/ConnectionActions.swift",
            "Sources/DrakkarServices/Connections/",
            "Sources/DrakkarModel/Automations/Connection.swift",
            "Sources/DrakkarModel/Automations/Connection+Config.swift",
            "Sources/DrakkarModel/Automations/ConnectionViews.swift",
            "Sources/DrakkarModel/Automations/ConnectionName.swift",
            "Sources/DrakkarHost/Connections/EngineConnections.swift",
            "Sources/DrakkarHost/Connections/EngineConnections+Deletes.swift",
            "Sources/DrakkarState/Automations/AutomationNotice.swift",
            "Sources/DrakkarUI/Components/SwiftUIKit.swift",
        ),
        summary:
            "Settings › Connections: nothing is tested until Test connection, in the card and in Add; the list has no "
            + "status; a failed last call shows in its card with a notice that opens it; JSON with ${NAME} waits for "
            + "its value; invalid JSON gives the reason; a change "
            + "from outside waits for Allow, read-only; the config's wrapped rows all in sight; Secret, renamed with its "
            + "value, the eye of Change "
            + "secret, SSH, delete in use with Undo, Import; a new "
            + "folder's name takes the keyboard from Search settings; Add connection… of a folder's menu adds into it; folders in "
            + "names, dragging rows and folders, clashes refused, a secret's env name; a folder bound to an open project "
            + "from Bound to… of its menu, asking first while automations of none use it, its chip, the panel's line and "
            + "Undo, a row naming no binding; a "
            + "move into a bound folder asks the same and has Undo; BOUND TO under Change offers a closed project of "
            + "a Welcome group, its filter narrows it, ↵ ticks and the menu stays, Esc empties the filter, then closes; "
            + "one-line rows with the environment and the binding at the right and the address on hover, on a list "
            + "like the user's; a connection of an unknown kind left out, with no row, written out of the file"
    ) { s in
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let live = support.appending(path: "connections.json", directoryHint: .notDirectory)
        let allowed = support.appending(path: "connections-allowed.json", directoryHint: .notDirectory)
        let connections = s.app.store.connections
        let settings = try await openPage(s)

        try await testOnlyAsked(s, settings: settings, connections: connections)
        try await addJSON(s, settings: settings, connections: connections, live: live)
        try await outsideChange(s, settings: settings, connections: connections, live: live, allowed: allowed)
        try await wrappedConfig(s, settings: settings)
        try await invalidInPanel(s, settings: settings, live: live)
        try await addSecret(s, settings: settings, connections: connections, live: live)
        try await revealSecret(s, settings: settings)
        try await renameSecret(s, settings: settings, connections: connections)
        try await addSSH(s, settings: settings, connections: connections)
        try await renameInPlace(s, settings: settings, connections: connections)
        try await trustHost(s, settings: settings, connections: connections)
        try await deleteUsed(s, settings: settings, connections: connections, live: live)
        try await importFromAgent(s, settings: settings, connections: connections, live: live)
        try await folders(s, settings: settings, connections: connections, live: live)
        try await bindFolder(s, settings: settings, connections: connections, live: live)
        try await boundToFilter(s, settings: settings, connections: connections)
        try await userList(s, settings: settings, connections: connections)
        try await unknownKind(s, settings: settings, connections: connections, live: live)
    }

    private static func openPage(_ s: ScenarioContext) async throws -> NSWindow {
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
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            shown = try s.ui.settingsWindow()
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Connections in the list") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Connections", in: settings)
            try s.check(
                s.ui.showsText("No connections yet", in: settings),
                "the empty state",
                got: s.ui.accessibilityDump(of: settings)
            )
        }
        await s.shot("empty", of: settings)
        return settings
    }

    // MARK: - The row shown

    /// Writes `list` to the files as the form does and has the store read them, with no check of its own: what an
    /// earlier launch left looks like this.
    static func writePastTheStore(_ list: [Connection], s: ScenarioContext) async throws {
        let config = connectionsFiles(s)
        for connection in list {
            _ = try await config.saveFromForm(connection, replacing: nil)
        }
        await s.app.store.connections.refresh()
    }

    private static func connectionsFiles(_ s: ScenarioContext) -> ConnectionsConfig {
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        return ConnectionsConfig(folder: AppSupportFolder(url: support), keychain: ThrowawayKeychain())
    }

    /// Tests nothing until the user asks.
    ///
    /// The list has no status, the card tests on Test connection, and its result goes with the card. The servers go
    /// again so the rest starts from the empty page.
    private static func testOnlyAsked(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        try await s.step("Click Automations") {
            try s.user.press(try s.ui.accessibleButton("Automations", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Run automations", in: settings)
        }
        try await s.prepare("An earlier launch left three MCP servers in the files") {
            let servers = earlierServers.map { name in
                Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: refusingURL)))
            }
            try await writePastTheStore(servers, s: s)
            try s.check(
                connections.listings.statuses.isEmpty,
                "nothing asked yet",
                got: "\(connections.listings.statuses)"
            )
        }
        try await s.step("Click Connections") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Connections", in: settings)
            _ = try s.ui.accessibleButton("Test connection", in: settings)
            let words = try rowWords("alpha", s, in: settings)
            try s.check(words.isEmpty, "alpha's row: nothing at its right", got: "\(words)")
            let tip = try rowTip("alpha", s, in: settings)
            try s.check(tip == "MCP · \(refusingURL)", "what it is on hover", got: tip)
            try requireUntested(connections, s: s)
            try s.check(!s.ui.showsText("failed", in: settings), "no status in the list", got: "failed shown")
        }
        await s.shot("list-no-dots", of: settings)

        try await s.step("Click Test connection in the card of alpha") {
            try s.user.press(try s.ui.accessibleButton("Test connection", in: settings))
        } expect: {
            guard case .failed(let failure)? = connections.testing.states["alpha"] else {
                throw ScenarioCheckFailure(
                    expected: "alpha's test failed, the port refusing",
                    actual: "\(String(describing: connections.testing.states["alpha"]))"
                )
            }
            try s.check(s.ui.showsText(failure.short, in: settings), "“\(failure.short)” in the row", got: "not shown")
            try s.check(s.ui.showsText(failure.detail, in: settings), "the reason in the box", got: "not shown")
            _ = try s.ui.accessibleButton("Test again", in: settings)
            // The refusing port answered alpha's test: one the page had started on its own would be over too.
            try s.check(
                connections.listings.statuses.isEmpty,
                "no server asked",
                got: "\(connections.listings.statuses)"
            )
            for name in earlierServers.dropFirst() {
                try s.check(connections.testing.states[name] == nil, "\(name) not tested", got: "tested")
                let words = try rowWords(name, s, in: settings)
                try s.check(words.isEmpty, "\(name)'s row: nothing at its right", got: "\(words)")
            }
        }
        await s.shot("card-test-failed", of: settings)

        try await s.step("Click bravo: alpha's result goes with its card") {
            try s.user.press(try s.ui.accessibleButton("bravo", in: settings))
        } expect: {
            try requireUntested(connections, s: s)
            _ = try s.ui.accessibleButton("Test connection", in: settings)
        }

        try await s.prepare("They leave the files") {
            let config = connectionsFiles(s)
            for name in earlierServers { try await config.remove(name) }
            await connections.refresh()
        }
        try await s.step("Look at the empty page") {
        } expect: {
            try s.check(s.ui.showsText("No connections yet", in: settings), "the empty state", got: "not shown")
        }
    }

    /// Fails when a server was asked or a test shows: only the user's Test connection asks one.
    private static func requireUntested(_ connections: ConnectionsStore, s: ScenarioContext) throws {
        try s.check(connections.testing.states.isEmpty, "no test", got: "\(connections.testing.states)")
        try s.check(connections.listings.statuses.isEmpty, "no server asked", got: "\(connections.listings.statuses)")
    }

    // MARK: - Add: JSON

    private static func addJSON(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        try await s.step("Click Add connection") {
            try s.user.press(try s.ui.accessibleButton("Add connection", in: settings))
        } expect: {
            let dialog = try s.ui.requireDialog("Add connection", in: settings)
            try requireAdd(s, enabled: false, in: settings, inside: dialog)
        }
        await s.shot("add", of: settings)

        try await s.step("Paste JSON with a missing comma") {
            try paste(brokenJSON, s, in: settings)
        } expect: {
            let text = dialogTexts(s, in: settings)
            try s.check(text.contains { $0.hasPrefix("Not valid JSON") }, "the reason in the dialog", got: "\(text)")
            try requireAdd(s, enabled: false, in: settings)
        }
        await s.shot("add-invalid", of: settings)

        try await s.step("Paste the mcpServers JSON with ${TRACKER_KEY}") {
            try paste(configJSON, s, in: settings)
        } expect: {
            _ = try field("Value of TRACKER_KEY", s, in: settings)
            let text = dialogTexts(s, in: settings)
            try s.check(text.contains("tracker"), "the server found in the JSON", got: "\(text)")
            try s.check(!text.contains { $0.hasPrefix("Not valid JSON") }, "no reason", got: "\(text)")
            try requireAdd(s, enabled: false, in: settings)
        }
        await s.shot("add-json", of: settings)

        try await s.step("Type the value of TRACKER_KEY") {
            try s.user.focus(try field("Value of TRACKER_KEY", s, in: settings).field)
            s.user.type(typedValue, in: settings)
        } expect: {
            try requireAdd(s, enabled: true, in: settings)
            try s.check(try s.ui.button("Test connection", in: settings).isEnabled, "the test link", got: "grey")
        }

        try await s.step("Click Test connection in the dialog: nothing listens on that port") {
            try s.user.press(try s.ui.button("Test connection", in: settings))
        } expect: {
            let text = dialogTexts(s, in: settings)
            try s.check(text.contains("Couldn't reach the server"), "the reason beside the link", got: "\(text)")
            _ = try s.ui.button("Test again", in: settings)
            try s.check(s.ui.dialog("Add connection", in: settings) != nil, "the dialog stays", got: "closed")
            try s.check(connections.entry(named: "tracker") == nil, "nothing added", got: "added")
        }
        await s.shot("add-test-failed", of: settings)

        try await s.step("Click Add") {
            try s.user.press(try s.ui.button("Add", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Add connection", in: settings) == nil, "the dialog closed", got: "still up")
            let file = try String(contentsOf: live, encoding: .utf8)
            try s.check(file.contains("${TRACKER_KEY}"), "${TRACKER_KEY} in the file", got: file)
            try s.check(!file.contains(typedValue), "the value not in the file", got: "it is")
            let hasValue = try await connections.hasValue("TRACKER_KEY", in: "tracker")
            try s.check(hasValue, "the value in Keychain", got: "none")
            try requireUntested(connections, s: s)
            _ = try s.ui.accessibleButton("Test connection", in: settings)
            try s.check(s.ui.showsText("Tools appear after a test", in: settings), "no tools yet", got: "not said")
        }
        await s.shot("added", of: settings)
    }

    // MARK: - A change from outside

    private static func outsideChange(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL,
        allowed: URL
    ) async throws {
        try await s.prepare("Change the URL in connections.json as an editor would") {
            let text = try String(contentsOf: live, encoding: .utf8)
            try text.replacing(refusingURL, with: otherURL).write(to: live, atomically: true, encoding: .utf8)
        }
        try await s.step("Look at the panel of tracker") {
        } expect: {
            _ = try s.ui.accessibleButton("Allow", in: settings)
            try s.check(s.ui.showsText("waits for Allow", in: settings), "waits for Allow", got: "not shown")
            try s.check(s.ui.showsText(readOnlyHint, in: settings), "the editor said read-only", got: "not shown")
            // Only what changed, under its group: the secret, which did not, stays out.
            let head = "This config changed outside Drakkar. It runs only after you allow it:"
            let box = s.ui.texts(after: head, count: 3, in: settings)
            try ScenarioCheckFailure.requireEqual(Array(box.prefix(2)), ["Added", "url \(otherURL)"], "the box")
            try s.check(
                box.last?.hasPrefix("Changed on disk · ") == true,
                "when it changed on disk under the rows",
                got: box.joined(separator: " | ")
            )
            try s.check(!s.ui.showsText("secret TRACKER_KEY", in: settings), "no row of the secret", got: "shown")
            let editor = try configEditor(s, in: settings)
            try s.check(!editor.isEditable, "the editor read-only", got: "editable")
            let file = try String(contentsOf: allowed, encoding: .utf8)
            try s.check(file.contains(refusingURL), "the last allowed config kept", got: file)
        }
        await s.shot("waits-for-allow", of: settings)

        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
            let file = try String(contentsOf: allowed, encoding: .utf8)
            try s.check(file.contains(otherURL), "the new URL allowed", got: file)
            let editor = try configEditor(s, in: settings)
            try s.check(editor.isEditable, "the editor editable", got: "read-only")
        }
    }

    // MARK: - Wrapped config

    private static func wrappedConfig(_ s: ScenarioContext, settings: NSWindow) async throws {
        let wide = settings.frame
        try await s.step("Narrow Settings until the config's long line wraps") {
            let narrow = NSSize(width: settings.minSize.width, height: wide.height)
            settings.setFrame(NSRect(origin: wide.origin, size: narrow), display: true)
        } expect: {
            let editor = try configEditor(s, in: settings)
            let lines = editor.string.split(separator: "\n", omittingEmptySubsequences: false).count
            let rows = try rowCount(of: editor, s: s)
            try s.check(rows > lines, "more rows than the \(lines) lines", got: "\(rows)")
            let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
            let shown = scroll.contentView.bounds.height
            try s.check(
                editor.frame.height <= shown,
                "all \(rows) rows in \(shown) pt",
                got: "\(editor.frame.height) pt"
            )
        }
        await s.shot("config-wrapped", of: settings)
        try await s.step("Widen Settings back") {
            settings.setFrame(wide, display: true)
        } expect: {
            let editor = try configEditor(s, in: settings)
            let scroll = try s.found(editor.enclosingScrollView, "the editor's scroll view")
            let shown = scroll.contentView.bounds.height
            try s.check(editor.frame.height <= shown, "all rows in \(shown) pt", got: "\(editor.frame.height) pt")
        }
    }

    /// The rows `editor` lays its text out in, wrapped ones too.
    private static func rowCount(of editor: NSTextView, s: ScenarioContext) throws -> Int {
        let layout = try s.found(editor.textLayoutManager, "the editor's layout")
        layout.ensureLayout(for: layout.documentRange)
        var rows = 0
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) {
            rows += $0.textLineFragments.count
            return true
        }
        return rows
    }

    // MARK: - JSON typed in the panel

    private static func invalidInPanel(_ s: ScenarioContext, settings: NSWindow, live: URL) async throws {
        var before = ""
        try await s.step("Type JSON with a missing comma in the panel's editor and leave it") {
            before = try String(contentsOf: live, encoding: .utf8)
            let editor = try configEditor(s, in: settings)
            settings.makeFirstResponder(editor)
            let whole = NSRange(location: 0, length: (editor.string as NSString).length)
            editor.insertText("{ \"url\": \"\(otherURL)\" \"headers\": {} }", replacementRange: whole)
            settings.makeFirstResponder(nil)
        } expect: {
            try s.check(
                s.ui.showsText("The last valid config keeps working.", in: settings),
                "the reason under the editor",
                got: s.ui.accessibilityDump(of: settings)
            )
            let editor = try configEditor(s, in: settings)
            try s.check(editor.string.contains("\"headers\": {}"), "what was typed stays", got: editor.string)
            let file = try String(contentsOf: live, encoding: .utf8)
            try s.check(file == before, "the file as it was", got: file)
        }
        await s.shot("panel-invalid", of: settings)
    }

    // MARK: - Add: Secret

    private static func addSecret(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        try await chooseAdd("Add connection", s, settings: settings)
        try await s.step("Look at Add connection") {
        } expect: {
            _ = try s.ui.requireDialog("Add connection", in: settings)
        }
        try await s.step("Pick Secret") {
            try s.user.press(try segment("Secret", s, in: settings))
        } expect: {
            _ = try field("Name", s, in: settings)
            try requireAdd(s, enabled: false, in: settings)
        }
        try await s.step("Type a name no env can have") {
            try s.user.focus(try field("Name", s, in: settings).field)
            s.user.type("not an env", in: settings)
        } expect: {
            let text = dialogTexts(s, in: settings)
            try s.check(text.contains { $0.contains("cannot be an env name") }, "the reason", got: "\(text)")
            try requireAdd(s, enabled: false, in: settings)
        }
        try await s.step("Type a good name and a value") {
            let name = try field("Name", s, in: settings)
            name.field.stringValue = ""
            try s.user.focus(name.field)
            s.user.type("DEPLOY_TOKEN", in: settings)
            try s.user.focus(try field("Value", s, in: settings).field)
            s.user.type(typedValue, in: settings)
        } expect: {
            try requireAdd(s, enabled: true, in: settings)
        }
        await s.shot("add-secret", of: settings)
        try await s.step("Click Add") {
            try s.user.press(try s.ui.button("Add", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Add connection", in: settings) == nil, "the dialog closed", got: "still up")
            let file = try String(contentsOf: live, encoding: .utf8)
            try s.check(file.contains("DEPLOY_TOKEN"), "the secret in the file by name", got: file)
            try s.check(!file.contains(typedValue), "the value not in the file", got: "it is")
            let hasValue = try await connections.hasValue("DEPLOY_TOKEN", in: "DEPLOY_TOKEN")
            try s.check(hasValue, "the value in Keychain", got: "none")
            try s.check(s.ui.showsText("Used by", in: settings), "the panel of a secret", got: "not shown")
        }
        await s.shot("secret", of: settings)
    }

    /// The test of prod-logs failed as nothing answers on its port, shown in its row with Test again.
    private static func checkRefused(
        _ s: ScenarioContext,
        _ connections: ConnectionsStore,
        in settings: NSWindow
    ) throws {
        guard case .failed(let failure)? = connections.testing.states["prod-logs"] else {
            throw ScenarioCheckFailure(
                expected: "the test failed, the port refusing",
                actual: "\(String(describing: connections.testing.states["prod-logs"]))"
            )
        }
        try s.check(s.ui.showsText(failure.short, in: settings), "“\(failure.short)” in the row", got: "not shown")
        try s.check(s.ui.showsText(failure.detail, in: settings), "the box under it", got: "not shown")
        try s.check(failure.detail.contains("127.0.0.1:1"), "the host and port named", got: failure.detail)
        _ = try s.ui.accessibleButton("Test again", in: settings)
    }

    // MARK: - Add: SSH

    private static func addSSH(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        try await chooseAdd("Add connection", s, settings: settings)
        try await s.step("Look at Add connection") {
        } expect: {
            _ = try s.ui.requireDialog("Add connection", in: settings)
        }
        try await s.step("Pick SSH") {
            try s.user.press(try segment("SSH", s, in: settings))
        } expect: {
            _ = try field("Host", s, in: settings)
            try requireAdd(s, enabled: false, in: settings)
        }
        try await s.step("Fill the form and open the Key menu") {
            for (label, text) in [("Name", "prod-logs"), ("Host", "127.0.0.1"), ("User", "j.novak")] {
                try s.user.focus(try field(label, s, in: settings).field)
                s.user.type(text, in: settings)
            }
            let port = try field("Port", s, in: settings)
            port.field.stringValue = ""
            try s.user.focus(port.field)
            s.user.type("1", in: settings)
            try s.user.press(try keySelect(s, in: settings))
        } expect: {
            _ = try s.ui.menuItem("Paste a key…", in: settings)
        }
        try await s.step("Choose Paste a key…") {
            try s.user.press(try s.ui.menuItem("Paste a key…", in: settings))
        } expect: {
            _ = try field("Passphrase", s, in: settings)
            try requireAdd(s, enabled: false, in: settings)
        }
        try await s.step("Paste a key") {
            let area = try s.found(
                s.ui.views(in: settings).compactMap { $0 as? NSTextView }.first {
                    $0.accessibilityLabel() == "Private key"
                },
                "the key's field"
            )
            settings.makeFirstResponder(area)
            area.insertText(
                "-----BEGIN OPENSSH PRIVATE KEY-----\nexample\n-----END OPENSSH PRIVATE KEY-----",
                replacementRange: NSRange(location: 0, length: 0)
            )
        } expect: {
            try requireAdd(s, enabled: true, in: settings)
        }
        await s.shot("add-ssh", of: settings)
        try await s.step("Click Add: it saves and tests the host at once; nothing answers on that port") {
            try s.user.press(try s.ui.button("Add", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Add connection", in: settings) == nil, "the dialog closed", got: "still up")
            _ = try s.notice("prod-logs added", in: settings)
            try s.check(s.ui.showsText("Host", in: settings), "the fields of the panel", got: "not shown")
            let tip = try rowTip("prod-logs", s, in: settings)
            try s.check(tip == "SSH · 127.0.0.1", "the host on hover", got: tip)
            try checkRefused(s, connections, in: settings)
        }
        await s.shot("card-test-failed-ssh", of: settings)
        try await s.step("Click Test again: the port still refuses") {
            try s.user.press(try s.ui.accessibleButton("Test again", in: settings))
        } expect: {
            try checkRefused(s, connections, in: settings)
        }
        await s.shot("card-test-failed-ssh", of: settings)
        try await s.prepare("A host that lets the key in: its test went through") {
            connections.testing.show(.passed(.connected(seconds: 0.4)), of: "prod-logs")
        }
        try await s.step("Look at the test row") {
        } expect: {
            try s.check(s.ui.showsText("Connected · 0.4 s", in: settings), "Connected · 0.4 s", got: "not shown")
        }
        await s.shot("card-test-ok", of: settings)
        try await lastCallFailed(s, settings: settings, connections: connections)
        try await markProduction(s, settings: settings, connections: connections)
    }

    /// Environment in the card: its menu ticks None, production picked saves at once; the row says prod, and its
    /// hover production.
    private static func markProduction(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        try await s.step("Open Environment in the card of prod-logs") {
            try s.user.press(try s.ui.accessibleButton("Environment", in: settings))
        } expect: {
            _ = try s.ui.menuItem("production", in: settings)
            _ = try s.ui.menuItem("None", in: settings)
        }
        await s.shot("environment-menu", of: settings)
        try await s.step("Choose production") {
            try s.user.press(try s.ui.menuItem("production", in: settings))
        } expect: {
            let marked = connections.entry(named: "prod-logs")?.allowed?.environment
            try s.check(marked == .production, "prod-logs in production", got: "\(String(describing: marked))")
            let field = try s.ui.accessibleButton("Environment", in: settings).value
            try s.check(field == "production", "the field reading production", got: "\(field ?? "nothing")")
            let words = try rowWords("prod-logs", s, in: settings)
            try s.check(words == ["prod"], "the row naming prod alone", got: "\(words)")
            let tip = try rowTip("prod-logs", s, in: settings)
            try s.check(tip == "SSH · 127.0.0.1 · production", "production on hover", got: tip)
        }
        await s.shot("environment-production", of: settings)
    }

    /// A call that did not get through shows in the card until one does, and a notice opens the card.
    private static func lastCallFailed(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        let place = ConnectionFailure.SSHPlace(user: "j.novak", host: "127.0.0.1", port: 1, key: "the pasted key")
        try await s.prepare("An agent's call of prod-logs timed out, as its gateway notes it") {
            s.app.store.appWindows.isSettingsInFront = true
            let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
            await ConnectionServices.callJournal(of: support).note(
                "prod-logs",
                failure: .timedOut(place, seconds: 15),
                caller: "claude in shop",
                at: Date(timeIntervalSinceNow: -300)
            )
        }
        var told: NoticeView?
        try await s.step("Look at the notice") {
        } expect: {
            told = try s.notice("prod-logs: last call failed", saying: "Timed out after 15 s", in: settings)
        }
        await s.shot("last-call-notice", of: settings)
        try await s.prepare("The pointer rests on the notice, which keeps it") {
            s.app.store.noticeCenter.hold(.settings)
        }
        try await s.step("Click tracker") {
            try s.user.press(try s.ui.accessibleButton("tracker", in: settings))
        } expect: {
            try s.check(connections.testing.states["prod-logs"] == nil, "the test gone with its card", got: "kept")
        }
        try await s.step("Click Open in the notice") {
            let notice = try s.found(told, "the notice")
            try s.user.press(try s.ui.button("Open", in: settings, inside: notice))
        } expect: {
            let line = "Last call failed · 5 min ago — Timed out after 15 s"
            try s.check(s.ui.showsText(line, in: settings), "“\(line)”", got: "not shown")
            try s.check(
                s.ui.showsText(startingWith: "claude in shop called it at ", in: settings),
                "who called, in the box",
                got: "not shown"
            )
            _ = try s.ui.accessibleButton("Test again", in: settings)
        }
        await s.shot("last-call-failed", of: settings)
        try await s.prepare("The pointer leaves the notices") {
            s.app.store.noticeCenter.release(.settings)
        }
    }

    // MARK: - Rename

    private static func renameInPlace(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        try await s.prepare("Make an automation that uses prod-logs") {
            let automation = Automation(id: UUID(), name: "Server logs", tools: ["prod-logs.exec"])
            try await s.app.store.automations.create(automation)
        }
        try await s.step("Right-click prod-logs and choose Rename") {
            try s.user.showMenu(of: try rowMenu("prod-logs", s, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Rename", in: settings)
        }
        try await s.step("Choose Rename") {
            try s.user.press(try s.ui.accessibleButton("Rename", in: settings))
        } expect: {
            _ = try nameField("prod-logs", s, in: settings)
        }
        try await s.step("Type a name that is taken and press ↵") {
            try s.user.focus(try nameField("prod-logs", s, in: settings))
            s.user.type("tracker\n", in: settings)
        } expect: {
            let reason = "Couldn’t save: there is already a connection named tracker"
            try s.check(s.ui.showsText(reason, in: settings), "the reason under the name", got: "not shown")
            try s.check(connections.entry(named: "prod-logs") != nil, "the name as it was", got: "changed")
        }
        await s.shot("rename-taken", of: settings)
        try await s.step("Type a free name and press ↵") {
            try s.user.focus(try nameField("tracker", s, in: settings))
            s.user.type("edge-logs\n", in: settings)
        } expect: {
            try s.check(connections.entry(named: "edge-logs") != nil, "the new name", got: "not there")
            try s.check(connections.entry(named: "prod-logs") == nil, "the old name gone", got: "still there")
            let hasValue = try await connections.hasValue("SSH_PRIVATE_KEY", in: "edge-logs")
            try s.check(hasValue, "the pasted key moved along", got: "not moved")
            let tools = s.app.store.automations.entries.first { $0.automation?.name == "Server logs" }?.automation?
                .tools
            try s.check(tools == ["edge-logs.exec"], "the automation's tool renamed", got: "\(tools ?? [])")
            let reason = "Couldn’t save: there is already a connection named tracker"
            try s.check(!s.ui.showsText(reason, in: settings), "no reason left", got: "still shown")
        }
    }

    /// A plain secret renamed in its card keeps its value, under its new env name, and so on the way back.
    private static func renameSecret(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        for (old, new) in [("DEPLOY_TOKEN", "RELEASE_TOKEN"), ("RELEASE_TOKEN", "DEPLOY_TOKEN")] {
            try await s.step("Type \(new) over \(old) in its card and press ↵") {
                try s.user.focus(try nameField(old, s, in: settings))
                s.user.type("\(new)\n", in: settings)
            } expect: {
                try s.check(connections.entry(named: new) != nil, "the new name", got: "not there")
                try s.check(connections.entry(named: old) == nil, "the old name gone", got: "still there")
                let hasValue = try await connections.hasValue(new, in: new)
                try s.check(hasValue, "the value under \(new)", got: "none")
                let hasOld = try await connections.hasValue(old, in: old)
                try s.check(!hasOld, "nothing left under \(old)", got: "a value")
                try s.check(s.ui.showsText("in Keychain", in: settings), "the value in Keychain", got: "not shown")
                try s.check(!s.ui.showsText("not set", in: settings), "no value missing", got: "not set")
            }
        }
    }

    // MARK: - The host's key

    private static func trustHost(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        let server = SSHServer(host: "127.0.0.1", port: 1, user: "j.novak", key: .stored)
        let key = SSHHostKey(line: "[127.0.0.1]:1 ssh-ed25519 AAAAexample", fingerprint: "SHA256:example")
        try await s.prepare("A test finds a host nobody trusted yet") {
            connections.testing.show(SSHHostQuestion(server: server, key: key), of: "edge-logs")
        }
        try await s.step("Look at the question") {
        } expect: {
            _ = try s.ui.requireDialog("Trust this server?", in: settings)
        }
        await s.shot("trust", of: settings)
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.button("Cancel", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Trust this server?", in: settings) == nil, "the question gone", got: "still up")
            guard case .failed(let failure)? = connections.testing.states["edge-logs"], failure.cause == .notTrusted
            else {
                throw ScenarioCheckFailure(
                    expected: "the test ended: Server not trusted",
                    actual: "\(String(describing: connections.testing.states["edge-logs"]))"
                )
            }
            _ = try s.ui.accessibleButton("Trust this server…", in: settings)
        }
        try await s.prepare("A later test asks again") {
            connections.testing.show(SSHHostQuestion(server: server, key: key), of: "edge-logs")
        }
        try await s.step("Click Trust") {
        } expect: {
            _ = try s.ui.requireDialog("Trust this server?", in: settings)
        }
        try await s.step("Click Trust in the question") {
            try s.user.press(try s.ui.button("Trust", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Trust this server?", in: settings) == nil, "the question gone", got: "still up")
            let isConfirmed = await connections.testing.isHostConfirmed(server)
            try s.check(isConfirmed, "the key trusted", got: "not trusted")
        }
    }

    // MARK: - Delete in use

    /// Why is on the automation's Tools, not beside the word.
    private static let stoppedReason = "failed"

    private static func deleteUsed(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        try await s.prepare("Make an automation that uses tracker") {
            let automation = Automation(id: UUID(), name: automationName, tools: ["tracker.create"])
            try await s.app.store.automations.create(automation)
            // Behind other apps Settings never gets the keyboard, and a click in it means the user is there.
            s.app.store.appWindows.isSettingsInFront = true
        }
        try await s.step("Open the menu of tracker") {
            try s.user.showMenu(of: try rowMenu("tracker", s, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Test connection", in: settings)
            _ = try s.ui.accessibleButton("Delete…", in: settings)
        }
        await s.shot("row-menu", of: settings)
        try await s.step("Choose Delete…") {
            try s.user.press(try s.ui.accessibleButton("Delete…", in: settings))
        } expect: {
            _ = try s.ui.requireDialog("Delete tracker?", in: settings)
            try s.check(!s.ui.labels(automationName, in: settings).isEmpty, "the automation named", got: "not named")
        }
        await s.shot("delete-used", of: settings)
        var undo: NoticeView?
        try await s.step("Click Delete") {
            try s.user.press(try s.ui.button("Delete", in: settings))
        } expect: {
            try s.check(connections.entry(named: "tracker") == nil, "tracker gone", got: "still there")
            undo = try s.notice("Deleted tracker", in: settings)
            try s.check(
                !s.ui.labels("\(automationName) stopped.", in: settings).isEmpty,
                "the automation it stopped named",
                got: "not named"
            )
            let records = s.app.store.inbox.items.filter { $0.automationName == automationName }
            try s.check(records.isEmpty, "nothing in the Inbox", got: "\(records.count)")
        }
        try await s.step("Click Automations: it stands") {
            try s.user.press(try s.ui.accessibleButton("Automations", in: settings))
        } expect: {
            try s.check(s.ui.showsText(stoppedReason, in: settings), "“\(stoppedReason)”", got: "not said")
            let automations = s.app.store.automations
            let entry = try s.found(
                automations.entries.first { $0.automation?.name == automationName },
                "the automation’s row"
            )
            try ScenarioCheckFailure.requireEqual(
                automations.missingConnections(of: entry),
                ["tracker"],
                "what it misses"
            )
        }
        await s.shot("automation-stopped", of: settings)
        try await s.step("Click Connections") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Connections", in: settings)
        }
        try await s.step("Click Undo") {
            let notice = try s.found(undo, "the notice")
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            try s.check(connections.entry(named: "tracker") != nil, "tracker back", got: "gone")
            let file = try String(contentsOf: live, encoding: .utf8)
            try s.check(file.contains("tracker"), "tracker in the file", got: file)
            let hasValue = try await connections.hasValue("TRACKER_KEY", in: "tracker")
            try s.check(hasValue, "its value still in Keychain", got: "none")
        }
    }

    // MARK: - Import

    private static func importFromAgent(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        let source = s.root.url.appending(path: "home/.claude.json", directoryHint: .notDirectory)
        let original = """
            {
              "mcpServers": {
                "tracker": { "url": "\(refusingURL)" },
                "notes": { "url": "\(refusingURL)", "headers": { "Authorization": "imported-value" } }
              }
            }
            """
        try await s.prepare("Write what the agent has in its settings") {
            try original.write(to: source, atomically: true, encoding: .utf8)
            try s.check(
                connections.importPlace == "~/.claude.json",
                "the scenario's own file",
                got: "\(connections.importPlace ?? "")"
            )
        }
        try await s.step("Click Import from Claude") {
            try s.user.press(try s.ui.accessibleButton("Import from Claude", in: settings))
        } expect: {
            _ = try s.ui.requireDialog("Import from Claude", in: settings)
            _ = try s.ui.button("Import 1", in: settings)
            try s.check(!s.ui.labels("already added", in: settings).isEmpty, "tracker already added", got: "not said")
        }
        await s.shot("import", of: settings)
        try await s.step("Click Import 1") {
            try s.user.press(try s.ui.button("Import 1", in: settings))
        } expect: {
            try s.check(connections.entry(named: "notes") != nil, "notes added", got: "not added")
            let file = try String(contentsOf: live, encoding: .utf8)
            try s.check(!file.contains("imported-value"), "the value moved out of the config", got: file)
            let hasValue = try await connections.hasValue("AUTHORIZATION", in: "notes")
            try s.check(hasValue, "the value in Keychain", got: "none")
            let settingsFile = try String(contentsOf: source, encoding: .utf8)
            try s.check(settingsFile == original, "the agent's own settings as they were", got: settingsFile)
        }
    }

    // MARK: - Folders

    /// New folder from Add: the name typed in the list, kept kebab-case, a taken one or Drakkar's own refused with the
    /// reason; a row's menu moves a connection in, its tools and the automations that use them taking the folder,
    /// and a click on the folder hides it.
    private static func folders(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        try await startFolder(s, settings: settings, shot: "new-folder-focus")
        try await s.step("Type Prod and press ↵") {
            s.user.type("Prod\n", in: settings)
        } expect: {
            try s.check(
                connections.snapshot.folders == [ConnectionFolder(name: "prod")],
                "an empty folder prod",
                got: "\(connections.snapshot.folders)"
            )
            let file = try String(contentsOf: live, encoding: .utf8)
            try s.check(file.contains("\"folders\""), "the folder in connections.json", got: file)
            _ = try folderRow("prod", s, in: settings)
        }

        try await startFolder(s, settings: settings)
        try await s.step("Type prod and press ↵") {
            s.user.type("prod\n", in: settings)
        } expect: {
            let reason = "there is already a folder prod"
            try s.check(s.ui.showsText(reason, in: settings), "“\(reason)”", got: "no reason")
            try s.check(
                connections.snapshot.folders.count == 1,
                "no second folder",
                got: "\(connections.snapshot.folders)"
            )
        }
        await s.shot("folder-taken", of: settings)
        for (typed, reason) in [
            ("tracker", "there is already a connection tracker"), ("drakkar", "drakkar is Drakkar’s own name"),
        ] {
            try await s.step("Type \(typed) over it and press ↵") {
                s.user.type(String(repeating: "\u{7f}", count: 8) + "\(typed)\n", in: settings)
            } expect: {
                try s.check(s.ui.showsText(reason, in: settings), "“\(reason)”", got: "no reason")
                try s.check(
                    connections.snapshot.folders.count == 1,
                    "no second folder",
                    got: "\(connections.snapshot.folders)"
                )
            }
        }
        await s.shot("folder-reserved", of: settings)
        try await s.step("Type Empty over it and press ↵") {
            s.user.type(String(repeating: "\u{7f}", count: 8) + "Empty\n", in: settings)
        } expect: {
            let names = connections.snapshot.folders.map(\.name)
            try s.check(names == ["prod", "empty"], "prod and an empty folder", got: "\(names)")
            _ = try folderRow("empty", s, in: settings)
        }
        try await addInFolder(s, settings: settings, connections: connections)

        try await s.step("Right-click edge-logs") {
            try s.user.showMenu(of: try rowMenu("edge-logs", s, in: settings))
        } expect: {
            try s.check(s.ui.showsText("MOVE TO", in: settings), "the Move to heading", got: "not shown")
            _ = try s.ui.accessibleButton("New folder…", in: settings)
            try s.check(
                s.ui.accessibleButtons("Remove from folder", in: settings).isEmpty,
                "nothing to remove from",
                got: "shown"
            )
        }
        await s.shot("move-menu", of: settings)
        try await s.step("Choose prod") {
            // The folder's own row reads prod too, and the menu lies over the page after it.
            let item = try s.found(s.ui.accessibleButtons("prod", in: settings).last, "prod in the menu")
            try s.user.press(item)
        } expect: {
            let folder = connections.snapshot.folder(of: "prod.edge-logs")
            try s.check(folder == "prod", "prod.edge-logs in prod", got: "\(folder ?? "no folder")")
            let row = try folderRow("prod", s, in: settings)
            try s.check(
                row.value == "expanded, 1",
                "prod open with one connection",
                got: "\(row.value ?? "")"
            )
            _ = try rowMenu("prod.edge-logs", s, in: settings)
            let tools = s.app.store.automations.entries.first { $0.automation?.name == "Server logs" }?.automation?
                .tools
            try s.check(tools == ["prod.edge-logs.exec"], "the automation's tool in the folder", got: "\(tools ?? [])")
            let hasValue = try await connections.hasValue("SSH_PRIVATE_KEY", in: "prod.edge-logs")
            try s.check(hasValue, "the pasted key moved along", got: "not moved")
            try s.check(
                s.ui.showsText("prod / ", in: settings),
                "the folder before the name in the panel",
                got: "not shown"
            )
        }
        await s.shot("folder", of: settings)
        try await dragInList(s, settings: settings, connections: connections, live: live)
        try await clashes(s, settings: settings, connections: connections)
        try await secretInFolder(s, settings: settings, connections: connections)

        try await s.step("Click prod") {
            try s.user.press(try folderRow("prod", s, in: settings))
        } expect: {
            try s.check(s.ui.showsText("Holds", in: settings), "the folder's panel", got: "not shown")
            let row = try folderRow("prod", s, in: settings)
            try s.check(row.value == "collapsed, 4", "prod collapsed", got: "\(row.value ?? "")")
            try s.check(
                (try? rowMenu("prod.edge-logs", s, in: settings)) == nil,
                "prod.edge-logs hidden",
                got: "still in the list"
            )
            try s.check(connections.entry(named: "prod.tracker") != nil, "the rest stays", got: "gone")
        }
        await s.shot("folder-collapsed", of: settings)
    }

    /// Add connection… in a folder's menu, after Rename, opens Add connection; the connection it adds goes into that
    /// folder.
    private static func addInFolder(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        try await s.step("Right-click the folder empty") {
            try s.user.showMenu(of: try rowMenu("empty", s, in: settings))
        } expect: {
            for item in ["Rename", "Add connection…", "Bound to…"] {
                _ = try s.ui.accessibleButton(item, in: settings)
            }
            try s.check(!s.ui.showsText("BOUND TO", in: settings), "no list of projects", got: "shown")
            try s.check(s.ui.accessibleButtons("New folder", in: settings).isEmpty, "no New folder", got: "shown")
        }
        await s.shot("folder-menu", of: settings)
        try await s.step("Choose Add connection…") {
            try s.user.press(try s.ui.accessibleButton("Add connection…", in: settings))
        } expect: {
            _ = try s.ui.requireDialog("Add connection", in: settings)
        }
        try await s.step("Pick Secret") {
            try s.user.press(try segment("Secret", s, in: settings))
        } expect: {
            _ = try field("Value", s, in: settings)
        }
        try await s.step("Type a name and a value") {
            try s.user.focus(try field("Name", s, in: settings).field)
            s.user.type("IN_EMPTY", in: settings)
            try s.user.focus(try field("Value", s, in: settings).field)
            s.user.type("in-empty-value", in: settings)
        } expect: {
            try requireAdd(s, enabled: true, in: settings)
        }
        try await s.step("Click Add") {
            try s.user.press(try s.ui.button("Add", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Add connection", in: settings) == nil, "the dialog closed", got: "still up")
            try s.check(connections.entry(named: "empty.IN_EMPTY") != nil, "IN_EMPTY in empty", got: "not there")
            try s.check(connections.entry(named: "IN_EMPTY") == nil, "none outside folders", got: "there")
            let hasValue = try await connections.hasValue("IN_EMPTY", in: "empty.IN_EMPTY")
            try s.check(hasValue, "its value in Keychain", got: "none")
            _ = try rowMenu("empty.IN_EMPTY", s, in: settings)
        }
    }

    // MARK: - A folder of one project

    /// The folder prod, whose edge-logs an automation of the open project primrose uses, bound to primrose from its
    /// menu without a question: the automation no longer stands, the project's chip and the panel's line show; taken
    /// from primrose by the menu, it asks first, the automation stands again, and Undo binds it back.
    private static func bindFolder(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        let repo = try await s.prepare("Make the repository primrose") {
            try await s.disk.makeGitRepository("primrose")
        }
        _ = try await s.openProject(repo)
        try await s.prepare("The user comes back to Settings, over the project's window") {
            // Under the project's window AppKit would lay out none of what changes in it.
            settings.orderFront(nil)
            s.app.store.appWindows.isSettingsInFront = true
        }
        let project = try s.ui.project(at: repo)
        let path = try s.found(ConnectionReach.key(project.project.root.path(percentEncoded: false)), "its path")
        let name = project.project.name
        let night = "Night logs"
        try await s.prepare("Make \(night), an automation of \(name) that uses prod.edge-logs") {
            let automation = Automation(id: UUID(), name: night, projectPath: path, tools: ["prod.edge-logs.exec"])
            try await s.app.store.automations.create(automation)
        }
        func reason() -> String? {
            s.app.store.automations.entries.first { $0.automation?.name == night }?.automation
                .flatMap(connections.stopReason(of:))
        }
        try await s.step("Look at \(night)") {
        } expect: {
            // An automation of a project takes only what is bound to its project.
            let why = reason()
            try ScenarioCheckFailure.requireEqual(why, "prod.edge-logs isn't bound to \(name)", "why it stands")
        }

        try await s.step("Right-click the folder prod") {
            try s.user.showMenu(of: try rowMenu("prod", s, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Bound to…", in: settings)
        }
        try await s.step("Choose Bound to…") {
            try s.user.press(try s.ui.accessibleButton("Bound to…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("BOUND TO", in: settings), "the Bound to heading", got: "not shown")
            let titles = s.ui.projectChoiceTitles(in: settings)
            let top = [ConnectionsStore.allProjectsName, name]
            try s.check(Array(titles.prefix(2)) == top, "All projects, then the open \(name)", got: "\(titles)")
            let scratch = ConnectionsStore.scratchName
            try s.check(!titles.contains(scratch), "no \(scratch): it gets every connection", got: "\(titles)")
            let item = try s.ui.menuItem(name, in: settings)
            try s.check(!item.isAccessibilitySelected(), "\(name) not ticked", got: "ticked")
        }
        await s.shot("folder-project-menu", of: settings)
        try await s.step("Choose \(name)") {
            try s.user.press(try s.ui.menuItem(name, in: settings))
        } expect: {
            // The automations of no project take everything: binding stops none of them, and nothing asks.
            try s.check(s.ui.dialog("Bind prod to \(name)?", in: settings) == nil, "no question", got: "asked")
            let item = try s.ui.menuItem(name, in: settings)
            try s.check(item.isAccessibilitySelected(), "\(name) ticked, the menu open", got: "not ticked")
            try s.check(reason() == nil, "\(night) standing no longer", got: reason() ?? "")
            let bound = connections.snapshot.bindings.folder("prod").projects
            try s.check(bound == [path], "prod bound to \(path)", got: "\(bound)")
            let allowed = live.deletingLastPathComponent().appending(path: "connections-allowed.json")
            let file = try String(contentsOf: allowed, encoding: .utf8)
            try s.check(file.contains("\"bound_to\""), "the binding in the allowed copy", got: file)
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: settings)
        } expect: {
            try s.check(s.ui.projectChoiceTitles(in: settings).isEmpty, "the menu closed", got: "open")
        }
        try await s.step("Look at the folder prod") {
        } expect: {
            let row = try folderRow("prod", s, in: settings)
            try s.check(row.value?.hasSuffix(", \(name)") == true, "· \(name) after it", got: "\(row.value ?? "")")
        }
        await s.shot("folder-bound", of: settings)
        try await s.step("Click prod") {
            try s.user.press(try folderRow("prod", s, in: settings))
        } expect: {
            let words = "Everything in it, including connections added later, goes to agents of \(name) and Scratch"
            try s.check(s.ui.showsText(startingWith: words, in: settings), "the folder's plain words", got: "not said")
        }
        await s.shot("folder-pane-bound", of: settings)
        try await s.step("Look at prod in the list") {
        } expect: {
            let row = try folderRow("prod", s, in: settings)
            try s.check(row.value?.hasPrefix("expanded") == true, "prod open", got: "\(row.value ?? "")")
            _ = try rowMenu("prod.edge-logs", s, in: settings)
        }
        try await s.step("Click prod.edge-logs") {
            try s.user.press(try s.ui.accessibleButton("prod.edge-logs", in: settings))
        } expect: {
            try s.check(s.ui.showsText("· \(name)", in: settings), "“· \(name)”", got: "not said")
            let words = "Agents of \(name) and Scratch call it through Drakkar with connection_call"
            try s.check(s.ui.showsText(startingWith: words, in: settings), "who calls it", got: "not said")
            try s.check(s.ui.showsText("\(name) (folder)", in: settings), "Bound to from the folder", got: "not said")
            let row = try rowWords("prod.edge-logs", s, in: settings)
            try s.check(row == ["prod"], "only prod at the row's right: its folder says the rest", got: "\(row)")
        }
        await s.shot("pane-bound", of: settings)
        try await s.step("Click Change at Bound to") {
            try s.user.press(try s.ui.accessibleButton("Change Bound to", in: settings))
        } expect: {
            let panelHint = s.ui.showsText(startingWith: "To keep it from", in: settings)
            try s.check(!panelHint, "no hint in the panel", got: "said")
            let item = try s.ui.menuItem(name, in: settings)
            let hint = "From folder: move it out to drop \(name)"
            try ScenarioCheckFailure.requireEqual(item.toolTip, hint, "the hint of \(name), which the folder gives")
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: settings)
        } expect: {
            try s.check(s.ui.projectChoiceTitles(in: settings).isEmpty, "the menu closed", got: "open")
        }
        let shop = repo.deletingLastPathComponent().appending(path: "shop", directoryHint: .isDirectory)
        try await s.prepare("prod.edge-logs is bound to shop too, a project not open, beside its folder's \(name)") {
            _ = try await connections.bind(
                connection: "prod.edge-logs",
                to: ConnectionBinding(projects: [shop.path(percentEncoded: false)]),
                notifying: false
            )
        }
        try await s.step("Look at the row of edge-logs") {
        } expect: {
            // The folder's header says \(name); the row only what it adds.
            let words = try rowWords("prod.edge-logs", s, in: settings)
            try s.check(words == ["prod", "also shop"], "prod, also shop under the name", got: "\(words)")
            let tip = try rowTip("prod.edge-logs", s, in: settings)
            try s.check(tip.hasPrefix("SSH · "), "how it is reached on hover", got: tip)
            try s.check(s.ui.showsText("· \(name), shop", in: settings), "the panel's line", got: "not said")
        }
        await s.shot("row-also", of: settings)
        try await s.prepare("prod.edge-logs is bound to its folder's alone again") {
            _ = try await connections.bind(connection: "prod.edge-logs", to: .none, notifying: false)
        }
        try await unbindUsed(s, settings: settings, name: name, user: night, reason: reason)
        try await moveIntoBound(s, settings: settings, path: path, name: name, user: night)
    }

    /// The folder prod, bound to the project whose automation uses it, unticked in BOUND TO: it asks first, naming the
    /// automation and its project, tells what stopped, and Undo binds it back.
    private static func unbindUsed(
        _ s: ScenarioContext,
        settings: NSWindow,
        name: String,
        user: String,
        reason: () -> String?
    ) async throws {
        let connections = s.app.store.connections
        try await s.step("Right-click the folder prod") {
            try s.user.showMenu(of: try rowMenu("prod", s, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Bound to…", in: settings)
        }
        try await s.step("Choose Bound to…") {
            try s.user.press(try s.ui.accessibleButton("Bound to…", in: settings))
        } expect: {
            let item = try s.ui.menuItem(name, in: settings)
            try s.check(item.isAccessibilitySelected(), "\(name) ticked", got: "not ticked")
        }
        try await s.step("Choose \(name)") {
            try s.user.press(try s.ui.menuItem(name, in: settings))
        } expect: {
            _ = try s.ui.requireDialog("Unbind prod?", in: settings)
            try s.check(!s.ui.labels(user, in: settings).isEmpty, "\(user) named", got: "not named")
            try s.check(!s.ui.labels(name, in: settings).isEmpty, "its project named", got: "not named")
            try s.check(!connections.snapshot.bindings.folder("prod").isEmpty, "still bound", got: "unbound")
        }
        await s.shot("bind-used", of: settings)
        var undo: NoticeView?
        try await s.step("Click Unbind") {
            try s.user.press(try s.ui.button("Unbind", in: settings))
        } expect: {
            undo = try s.notice("prod is bound to no one", saying: "\(user) stopped.", in: settings)
            let bound = connections.snapshot.bindings.folder("prod")
            try s.check(bound.isEmpty, "prod bound to nobody", got: "\(bound)")
        }
        try await s.prepare("The pointer rests on the notice, which keeps it") {
            s.app.store.noticeCenter.hold(.settings)
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: settings)
        } expect: {
            try s.check(s.ui.projectChoiceTitles(in: settings).isEmpty, "the menu closed", got: "open")
            let row = try folderRow("prod", s, in: settings)
            let parts = row.value?.split(separator: ", ").count
            try s.check(parts == 2, "the header naming no one", got: "\(row.value ?? "")")
            try s.check(
                s.ui.showsText(startingWith: "Not bound: only Scratch's agents and automations of no", in: settings),
                "the plain words",
                got: "not said"
            )
            let why = reason()
            try ScenarioCheckFailure.requireEqual(why, "prod.edge-logs isn't bound to \(name)", "why it stands again")
        }
        try await s.step("Click Undo") {
            let notice = try s.found(undo, "the notice")
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            let bound = connections.snapshot.bindings.folder("prod")
            try s.check(!bound.isEmpty, "prod bound to \(name) again", got: "\(bound)")
            try s.check(reason() == nil, "\(user) standing no longer", got: reason() ?? "")
        }
        try await s.prepare("The pointer leaves the notices") {
            s.app.store.noticeCenter.release(.settings)
        }
    }

    /// A connection an automation of a project uses through its folder, moved into a folder bound to another project,
    /// asks first and tells it with Undo.
    private static func moveIntoBound(
        _ s: ScenarioContext,
        settings: NSWindow,
        path: String,
        name: String,
        user: String
    ) async throws {
        let connections = s.app.store.connections
        let billing = URL(filePath: path, directoryHint: .isDirectory).deletingLastPathComponent()
            .appending(path: "billing", directoryHint: .isDirectory).path(percentEncoded: false)
        try await s.prepare("prod is bound to \(name), the folder empty to billing, a project not open") {
            _ = try await connections.bind(folder: "prod", to: ConnectionBinding(projects: [path]), notifying: false)
            _ = try await connections.bind(
                folder: "empty",
                to: ConnectionBinding(projects: [billing]),
                notifying: false
            )
        }
        try await s.step("Right-click prod.edge-logs") {
            try s.user.showMenu(of: try rowMenu("prod.edge-logs", s, in: settings))
        } expect: {
            try s.check(s.ui.showsText("MOVE TO", in: settings), "the Move to heading", got: "not shown")
        }
        try await s.step("Choose empty") {
            // The folder's own row reads empty too, and the menu lies over the page after it.
            try s.user.press(try s.found(s.ui.accessibleButtons("empty", in: settings).last, "empty in the menu"))
        } expect: {
            _ = try s.ui.requireDialog("Move edge-logs to empty?", in: settings)
            try s.check(!s.ui.labels(user, in: settings).isEmpty, "\(user) named", got: "not named")
            try s.check(connections.entry(named: "prod.edge-logs") != nil, "not moved yet", got: "moved")
        }
        await s.shot("move-into-bound", of: settings)
        var undo: NoticeView?
        try await s.step("Click Move") {
            try s.user.press(try s.ui.button("Move", in: settings))
        } expect: {
            undo = try s.notice("Moved edge-logs to empty", saying: "\(user) stopped.", in: settings)
            try s.check(connections.entry(named: "empty.edge-logs") != nil, "in empty", got: "not moved")
        }
        try await s.step("Click Undo") {
            let notice = try s.found(undo, "the notice")
            try s.user.press(try s.ui.button("Undo", in: settings, inside: notice))
        } expect: {
            try s.check(connections.entry(named: "prod.edge-logs") != nil, "back in prod", got: "not back")
        }
        try await s.prepare("prod and empty are bound to nobody again") {
            _ = try await connections.bind(folder: "prod", to: .none, notifying: false)
            _ = try await connections.bind(folder: "empty", to: .none, notifying: false)
        }
    }

    /// A connection an agent adds to a folder shows the folder before its name and in the tool Allow names; one that
    /// would take a name the folder has, by the menu, a drag or the folder's delete, stays where it is with the reason.
    private static func clashes(_ s: ScenarioContext, settings: NSWindow, connections: ConnectionsStore) async throws {
        let host = SSHServer(host: "127.0.0.1", port: 1, user: "deploy", key: .file("~/.ssh/id_ed25519"))
        try await s.prepare("An agent adds landing to prod, and landing outside folders is there from before") {
            let author = AgentChangeAuthor(agent: .claude, place: "backend · main", savedAt: .now)
            let landing = Connection(name: "prod.landing", kind: .ssh(host))
            _ = try await connectionsFiles(s).ask(landing, by: author)
            try await writePastTheStore([Connection(name: "landing", kind: .ssh(host))], s: s)
        }
        try await s.step("Look at the list") {
        } expect: {
            _ = try s.ui.accessibleButton("prod.landing", in: settings)
            _ = try rowMenu("landing", s, in: settings)
        }
        try await s.step("Click landing in prod") {
            try s.user.press(try s.ui.accessibleButton("prod.landing", in: settings))
        } expect: {
            try s.check(s.ui.showsText("prod / ", in: settings), "the folder before the name", got: "not shown")
            _ = try nameField("landing", s, in: settings)
            try s.check(
                s.ui.showsText("tool prod.landing.exec", in: settings),
                "the tool with its folder",
                got: "not shown"
            )
        }
        await s.shot("folder-allow", of: settings)

        let refusal = "Couldn’t move: prod already has landing. Rename one of them first."
        try await s.step("Right-click landing outside folders") {
            try s.user.showMenu(of: try rowMenu("landing", s, in: settings))
        } expect: {
            try s.check(s.ui.showsText("MOVE TO", in: settings), "the Move to heading", got: "not shown")
        }
        try await s.step("Choose prod") {
            try s.user.press(try s.found(s.ui.accessibleButtons("prod", in: settings).last, "prod in the menu"))
        } expect: {
            try s.check(s.ui.showsText(refusal, in: settings), "“\(refusal)”", got: "not shown")
            try s.check(connections.entry(named: "landing") != nil, "landing where it was", got: "moved")
        }
        await s.shot("move-refused", of: settings)

        var held: NSView?
        try await s.step("Drag landing onto the middle of prod") {
            held = try s.user.hold(
                at: try middle(of: rowMenu("landing", s, in: settings)),
                movingTo: try middle(of: rowMenu("prod", s, in: settings)),
                in: settings
            )
        } expect: {
            try s.check(
                s.ui.showsText("prod already has landing", in: settings),
                "the reason on the copy",
                got: "not shown"
            )
            try s.check(!s.ui.showsText("Move to prod", in: settings), "no Move to prod", got: "shown")
        }
        await s.shot("drag-refused", of: settings)
        try await s.step("Let go") {
            try s.user.release(
                try s.found(held, "the view of the drag"),
                at: try middle(of: rowMenu("prod", s, in: settings)),
                in: settings
            )
        } expect: {
            try s.check(connections.entry(named: "landing") != nil, "landing where it was", got: "moved")
        }

        try await s.step("Right-click the folder prod") {
            try s.user.showMenu(of: try rowMenu("prod", s, in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Rename", in: settings)
        }
        try await s.step("Choose Delete") {
            // The panel's Delete reads the same; the menu's lies over the list, left of it.
            let item = s.ui.accessibleButtons("Delete", in: settings).min { left, right in
                (left.object.accessibilityFrame?().minX ?? 0) < (right.object.accessibilityFrame?().minX ?? 0)
            }
            try s.user.press(try s.found(item, "Delete in the menu"))
        } expect: {
            _ = try s.notice(
                "Couldn’t delete prod",
                saying: "Its landing would move up next to landing. Rename one of them first.",
                in: settings
            )
            try s.check(connections.snapshot.folder(of: "prod.landing") == "prod", "the folder kept", got: "gone")
        }
        await s.shot("folder-delete-refused", of: settings)
    }

    /// A plain secret an automation takes moves into a folder without a question: it goes in the same variable there,
    /// and the automation follows its new name.
    private static func secretInFolder(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore
    ) async throws {
        try await s.prepare("Make an automation that takes DEPLOY_TOKEN") {
            let automation = Automation(id: UUID(), name: "Deploy", tools: ["secret(DEPLOY_TOKEN)"])
            try await s.app.store.automations.create(automation)
        }
        try await s.step("Right-click DEPLOY_TOKEN") {
            try s.user.showMenu(of: try rowMenu("DEPLOY_TOKEN", s, in: settings))
        } expect: {
            try s.check(s.ui.showsText("MOVE TO", in: settings), "the Move to heading", got: "not shown")
        }
        try await s.step("Choose prod") {
            try s.user.press(try s.found(s.ui.accessibleButtons("prod", in: settings).last, "prod in the menu"))
        } expect: {
            try s.check(s.ui.dialog("Move DEPLOY_TOKEN to prod?", in: settings) == nil, "no question", got: "asked")
            try s.check(connections.entry(named: "prod.DEPLOY_TOKEN") != nil, "the secret in prod", got: "not there")
            let hasValue = try await connections.hasValue("DEPLOY_TOKEN", in: "prod.DEPLOY_TOKEN")
            try s.check(hasValue, "its value moved along", got: "not moved")
            let taken = s.app.store.automations.entries.first { $0.automation?.name == "Deploy" }?.automation?.tools
            try s.check(
                taken == ["secret(prod.DEPLOY_TOKEN)"],
                "the automation takes it from prod",
                got: "\(taken ?? [])"
            )
            try s.check(!s.ui.showsText("PROD_DEPLOY_TOKEN", in: settings), "no folder in the env name", got: "shown")
            let words = ConnectionBindingWords.secret(env: "DEPLOY_TOKEN", names: []).line
            try s.check(s.ui.showsText(startingWith: words, in: settings), "who gets it", got: "not said")
        }
        await s.shot("secret-env", of: settings)
    }

    /// Drags in the list: onto prod's header a row goes to the end of prod, Esc cancels first; prod's header dragged
    /// above the first row puts the folder first.
    private static func dragInList(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        var held: NSView?
        try await s.step("Drag tracker onto the middle of prod") {
            held = try s.user.hold(
                at: try middle(of: rowMenu("tracker", s, in: settings)),
                movingTo: try middle(of: rowMenu("prod", s, in: settings)),
                in: settings
            )
        } expect: {
            try s.check(s.ui.showsText("Move to prod", in: settings), "“Move to prod” on the copy", got: "not shown")
        }
        await s.shot("drag-into-folder", of: settings)
        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: settings)
        } expect: {
            try s.check(
                !s.ui.showsText("Move to prod", in: settings),
                "the drag cancelled",
                got: "the copy still there"
            )
        }
        try await s.step("Let go") {
            try s.user.release(
                try s.found(held, "the view of the drag"),
                at: try middle(of: rowMenu("prod", s, in: settings)),
                in: settings
            )
        } expect: {
            try s.check(connections.snapshot.folder(of: "tracker") == nil, "tracker where it was", got: "moved")
        }

        let first = try s.found(
            connections.snapshot.order.first.flatMap { item -> String? in
                if case .connection(let name) = item { return name }
                return nil
            },
            "a connection first in the list"
        )
        var top = NSPoint.zero
        try await s.step("Drag empty above \(first): the rows outside folders stay above the folders") {
            let row = try rowMenu(first, s, in: settings)
            top = row.convert(NSPoint(x: row.bounds.midX, y: 2), to: nil)
            held = try s.user.hold(at: try middle(of: rowMenu("empty", s, in: settings)), movingTo: top, in: settings)
        } expect: {
            try s.check(
                s.ui.showsText("Drop between rows or folders", in: settings),
                "no place among the rows",
                got: "a place"
            )
        }
        try await s.step("Move it to the top of prod") {
            let row = try rowMenu("prod", s, in: settings)
            top = row.convert(NSPoint(x: row.bounds.midX, y: 2), to: nil)
            try s.user.move(try s.found(held, "the view of the drag"), to: top, in: settings)
        } expect: {
            try s.check(s.ui.showsText("Move here", in: settings), "“Move here” on the copy", got: "not shown")
        }
        await s.shot("drag-folder", of: settings)
        try await s.step("Let go") {
            try s.user.release(try s.found(held, "the view of the drag"), at: top, in: settings)
        } expect: {
            let order = connections.snapshot.order
            let folders = order.filter { !$0.isConnection }
            try s.check(folders.first == .folder("empty"), "empty the first folder", got: "\(order)")
            try s.check(order.first == .connection(first), "\(first) still first", got: "\(order)")
            try s.check(
                connections.snapshot.folder(of: "tracker") == nil,
                "tracker still outside folders",
                got: "in one"
            )
        }

        try await s.step("Drag tracker onto the middle of prod and let go") {
            try s.user.drag(
                at: try middle(of: rowMenu("tracker", s, in: settings)),
                to: try middle(of: rowMenu("prod", s, in: settings)),
                in: settings
            )
        } expect: {
            let inside = connections.snapshot.folders.first { $0.name == "prod" }?.connections
            try s.check(inside == ["prod.edge-logs", "prod.tracker"], "tracker last in prod", got: "\(inside ?? [])")
            let tools = s.app.store.automations.entries.first { $0.automation?.name == automationName }?.automation?
                .tools
            try s.check(tools == ["prod.tracker.create"], "the automation's tool in the folder", got: "\(tools ?? [])")
            let file = try String(contentsOf: live, encoding: .utf8)
            let compact = file.filter { !$0.isWhitespace }
            let folders = #"{"folder":"empty"},{"folder":"prod"}"#
            try s.check(compact.contains(folders), "the folders' order in connections.json", got: file)
        }
        await s.shot("dropped-into-folder", of: settings)
    }

    /// The middle of a row's menu area, which covers the row, in the window.
    private static func middle(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// New folder in the menu of Add, the name's field taking the focus in the list.
    private static func startFolder(_ s: ScenarioContext, settings: NSWindow, shot: String? = nil) async throws {
        try await s.step("Click Search settings") {
            try s.user.focus(try searchField(s, in: settings))
        } expect: {
            let search = try searchField(s, in: settings)
            try s.check(search.currentEditor() != nil, "the search focused", got: s.ui.focus(in: settings))
        }
        try await chooseAdd("New folder", s, settings: settings)
        try await s.step("Look at the name's field") {
        } expect: {
            try s.check(s.ui.showsText("New folder name", in: settings), "the name's field", got: "not there")
            try s.check(s.ui.showsText("↵ create · Esc cancel", in: settings), "the key hint", got: "no hint")
            let field = try folderNameField(s, in: settings)
            try s.check(field.currentEditor() != nil, "the name focused", got: s.ui.focus(in: settings))
        }
        if let shot { await s.shot(shot, of: settings) }
    }

    private static func searchField(_ s: ScenarioContext, in window: NSWindow) throws -> NSTextField {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        let field = fields.first {
            ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "Search settings"
        }
        return try s.found(field, "the field Search settings")
    }

    /// Opens Add under the list and chooses `item` in its menu.
    private static func chooseAdd(_ item: String, _ s: ScenarioContext, settings: NSWindow) async throws {
        try await s.step("Click Add") {
            try s.user.press(try s.ui.accessibleButton("Add", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(item, in: settings)
        }
        try await s.step("Choose \(item)") {
            try s.user.press(try s.ui.accessibleButton(item, in: settings))
        } expect: {
            try s.check(
                s.ui.accessibleButtons("New folder", in: settings).isEmpty,
                "the menu closed",
                got: "still open"
            )
        }
    }

    /// The row of a folder, which reads whether it is open and how many it holds.
    static func folderRow(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> AccessibleElement {
        try s.found(
            s.ui.accessibleButtons(name, in: window).first {
                $0.value?.contains("expanded") == true || $0.value?.contains("collapsed") == true
            },
            "the folder row \(name)"
        )
    }

    private static func folderNameField(_ s: ScenarioContext, in window: NSWindow) throws -> NSTextField {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        let field = fields.first { ($0.placeholderAttributedString?.string ?? $0.placeholderString) == "name" }
        return try s.found(field, "the field of the folder's name")
    }

    // MARK: - Parts

    private static func paste(_ text: String, _ s: ScenarioContext, in window: NSWindow) throws {
        let area = try s.found(
            s.ui.views(in: window).compactMap { $0 as? NSTextView }.first {
                $0.accessibilityLabel() == "Server config as JSON"
            },
            "the config's field"
        )
        window.makeFirstResponder(area)
        area.insertText(text, replacementRange: NSRange(location: 0, length: (area.string as NSString).length))
    }

    static func field(_ label: String, _ s: ScenarioContext, in window: NSWindow) throws -> FieldBox {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? FieldBox }.first { $0.field.accessibilityLabel() == label },
            "the field \(label)"
        )
    }

    private static func segment(_ title: String, _ s: ScenarioContext, in window: NSWindow) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first { $0.accessibilityRole() == .radioButton && $0.accessibilityLabel() == title },
            "the segment \(title)"
        )
    }

    private static func rowMenu(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> FlowRowMenuView {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? FlowRowMenuView }.first { $0.label == "Menu for \(name)" },
            "the row of \(name)"
        )
    }

    /// The name edited in place in the panel, reading `text`.
    private static func nameField(_ text: String, _ s: ScenarioContext, in window: NSWindow) throws -> NSTextField {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.stringValue == text },
            "the name field reading \(text)"
        )
    }

    private static func keySelect(_ s: ScenarioContext, in window: NSWindow) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first { $0.accessibilityRole() == .popUpButton && $0.accessibilityLabel() == "Key" },
            "the Key select"
        )
    }

    private static func configEditor(_ s: ScenarioContext, in window: NSWindow) throws -> NSTextView {
        try s.found(
            s.ui.views(in: window).compactMap { $0 as? NSTextView }.first { !$0.isFieldEditor },
            "the config editor"
        )
    }

    private static func requireAdd(
        _ s: ScenarioContext,
        enabled: Bool,
        in window: NSWindow,
        inside container: NSView? = nil
    ) throws {
        let button = try s.ui.button("Add", in: window, inside: container)
        try s.check(
            button.isEnabled == enabled,
            "Add \(enabled ? "enabled" : "disabled")",
            got: button.isEnabled ? "enabled" : "disabled"
        )
    }

    private static func dialogTexts(_ s: ScenarioContext, in window: NSWindow) -> [String] {
        s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
    }
}
#endif
