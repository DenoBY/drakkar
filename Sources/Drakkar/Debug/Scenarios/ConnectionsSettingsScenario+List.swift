#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

extension ConnectionsSettingsScenario {
    /// Shows the list on data like the user's.
    ///
    /// A plain secret and a server outside folders at the top, a folder bound to a project and one bound to no one.
    /// Each row is one line: the kind icon, the name, at the right its environment's short name, then its own binding
    /// outside folders, only what it adds as `also …` in a bound folder, its projects plainly in a folder bound to no
    /// one, and nothing for no one; the folder's header says what the whole folder reaches, nothing when it reaches no
    /// one; a server moved to staging says stage; the address shows on hover.
    static func userList(_ s: ScenarioContext, settings: NSWindow, connections: ConnectionsStore) async throws {
        let projects = s.root.url.appending(path: "projects", directoryHint: .isDirectory)
        func project(_ name: String) -> String {
            projects.appending(path: name, directoryHint: .isDirectory).path(percentEncoded: false)
        }
        try await s.prepare("The list is the user's: ZABBIX_TOKEN, radar-reports, the folders primrose and xyz") {
            for name in connections.snapshot.entries.map(\.name) { _ = try await connections.delete(name) }
            for folder in connections.snapshot.folders.map(\.name) { _ = try await connections.deleteFolder(folder) }
            func ssh(_ name: String, _ host: String) -> Connection {
                var server = Connection(
                    name: name,
                    kind: .ssh(SSHServer(host: host, user: "deploy", key: .file("~/.ssh/id_rsa")))
                )
                server.environment = .production
                return server
            }
            try await writePastTheStore(
                [
                    Connection(name: "ZABBIX_TOKEN", kind: .secret),
                    ssh("radar-reports", "192.0.2.10"),
                    ssh("primrose.landing", "203.0.113.97"), ssh("primrose.app", "203.0.113.97"),
                    ssh("xyz.server1", "198.51.100.2"), ssh("xyz.server2", "198.51.100.5"),
                    ssh("xyz.prod-mysql", "198.51.100.6"),
                ],
                s: s
            )
            let bindings: [(String, [String])] = [
                ("radar-reports", ["radar-reports"]), ("xyz.server1", ["xyz-shop", "xyz-bot"]), ("xyz.server2", ["xyz-shop"]),
                ("xyz.prod-mysql", ["xyz-bot"]),
            ]
            for (name, names) in bindings {
                let binding = ConnectionBinding(projects: names.map(project))
                _ = try await connections.bind(connection: name, to: binding, notifying: false)
            }
            let primrose = ConnectionBinding(projects: [project("Primrose")])
            _ = try await connections.bind(folder: "primrose", to: primrose, notifying: false)
        }
        try await s.step("Click radar-reports") {
            try s.user.press(try s.ui.accessibleButton("radar-reports", in: settings))
        } expect: {
            try s.check(try connectionRow("radar-reports", s, in: settings).isSelected, "radar-reports picked", got: "not")
            let order = try rowOrder(
                ["ZABBIX_TOKEN", "radar-reports", "primrose", "primrose.landing", "xyz", "xyz.server1"],
                s,
                in: settings
            )
            try s.check(order, "the rows outside folders at the top, then the folders", got: "another order")
            let rows: [(String, [String])] = [
                ("ZABBIX_TOKEN", []), ("radar-reports", ["prod · radar-reports"]),
                ("primrose.landing", ["prod"]), ("primrose.app", ["prod"]),
                ("xyz.server1", ["prod · xyz-bot, xyz-shop"]), ("xyz.server2", ["prod · xyz-shop"]),
                ("xyz.prod-mysql", ["prod · xyz-bot"]),
            ]
            for (name, expected) in rows {
                let words = try rowWords(name, s, in: settings)
                try s.check(words == expected, "\(name): \(expected)", got: "\(words)")
            }
            let primrose = try folderRow("primrose", s, in: settings).value ?? ""
            try s.check(primrose.hasSuffix(", Primrose"), "PRIMROSE bound to Primrose", got: primrose)
            let xyz = try folderRow("xyz", s, in: settings).value ?? ""
            try s.check(xyz == "expanded, 3", "XYZ naming no one", got: xyz)
            try s.check(!s.ui.showsText("not bound", in: settings), "no not bound in the list", got: "shown")
            let tip = try rowTip("radar-reports", s, in: settings)
            try s.check(tip == "SSH · 192.0.2.10 · production", "the address on hover", got: tip)
            let secret = try rowTip("ZABBIX_TOKEN", s, in: settings)
            try s.check(secret == "secret · in Keychain", "a secret on hover", got: secret)
        }
        await s.shot("list-user", of: settings)

        try await s.prepare("primrose.app is bound to radar-reports too, beside its folder's Primrose") {
            let binding = ConnectionBinding(projects: [project("radar-reports")])
            _ = try await connections.bind(connection: "primrose.app", to: binding, notifying: false)
        }
        try await s.step("Look at the row of app") {
        } expect: {
            let words = try rowWords("primrose.app", s, in: settings)
            try s.check(words == ["prod · also radar-reports"], "only what it adds", got: "\(words)")
            let landing = try rowWords("primrose.landing", s, in: settings)
            try s.check(landing == ["prod"], "landing still says only prod", got: "\(landing)")
        }
        await s.shot("list-also", of: settings)

        try await s.step("Click server2") {
            try s.user.press(try s.ui.accessibleButton("xyz.server2", in: settings))
        } expect: {
            try s.check(try connectionRow("xyz.server2", s, in: settings).isSelected, "server2 picked", got: "not")
        }
        try await s.step("Open Environment in its card") {
            try s.user.press(try s.ui.accessibleButton("Environment", in: settings))
        } expect: {
            _ = try s.ui.menuItem("staging", in: settings)
        }
        try await s.step("Choose staging") {
            try s.user.press(try s.ui.menuItem("staging", in: settings))
        } expect: {
            let environment = connections.entry(named: "xyz.server2")?.allowed?.environment
            try s.check(environment == .staging, "server2 in staging", got: "\(String(describing: environment))")
            let words = try rowWords("xyz.server2", s, in: settings)
            try s.check(words == ["stage · xyz-shop"], "stage before its binding", got: "\(words)")
            let others = try rowWords("xyz.server1", s, in: settings)
            try s.check(others == ["prod · xyz-bot, xyz-shop"], "server1 still prod", got: "\(others)")
        }
        await s.shot("list-staging", of: settings)
    }

    /// The row of the connection `name`, not a folder's header that reads the same.
    static func connectionRow(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> AccessibleElement {
        try s.found(
            s.ui.accessibleButtons(name, in: window).first {
                $0.name == name && $0.value?.contains("expanded") != true && $0.value?.contains("collapsed") != true
            },
            "the row of \(name)"
        )
    }

    /// The words of the row of `name` after its name: its environment and binding, as one text.
    static func rowWords(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> [String] {
        let elements = s.ui.accessibleElements(in: window)
        let row = try connectionRow(name, s, in: window)
        guard let index = elements.firstIndex(where: { $0.object === row.object }) else { return [] }
        let inside = elements[(index + 1)...].prefix { $0.depth > row.depth }
        return Array(inside.filter { $0.role == .staticText }.map(\.name).dropFirst())
    }

    /// What the row of `name` shows on hover.
    static func rowTip(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> String {
        let row = try connectionRow(name, s, in: window)
        return (row.object.accessibilityHelp?() ?? nil) ?? ""
    }

    /// Whether the rows and folders `names` stand top to bottom in this order.
    private static func rowOrder(_ names: [String], _ s: ScenarioContext, in window: NSWindow) throws -> Bool {
        let elements = s.ui.accessibleElements(in: window)
        let places = try names.map { name in
            let row = try (try? connectionRow(name, s, in: window)) ?? folderRow(name, s, in: window)
            return elements.firstIndex { $0.object === row.object } ?? -1
        }
        return places == places.sorted() && !places.contains(-1)
    }
}
#endif
