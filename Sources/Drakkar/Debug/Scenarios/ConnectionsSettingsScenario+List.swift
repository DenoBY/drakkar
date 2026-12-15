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
    /// A row's first line is the kind icon, the name and at the right its environment's short name; under the name,
    /// its own binding outside folders, only what it adds as `also …` in a bound folder, its projects plainly in a
    /// folder bound to no one, past two names as `+N`; a row with nothing for that stays on one line. The folder's
    /// header says what the whole folder reaches, nothing when it reaches no one; a server moved to staging says
    /// stage; the address and all the projects show on hover.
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
                ("radar-reports", ["radar-reports"]), ("xyz.server1", ["xyz-shop", "xyz-bot"]),
                ("xyz.server2", ["xyz-shop", "xyz-bot", "xyz-site"]), ("xyz.prod-mysql", ["xyz-bot"]),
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
            try s.check(
                try connectionRow("radar-reports", s, in: settings).isSelected,
                "radar-reports picked",
                got: "not"
            )
            let order = try rowOrder(
                ["ZABBIX_TOKEN", "radar-reports", "primrose", "primrose.landing", "xyz", "xyz.server1"],
                s,
                in: settings
            )
            try s.check(order, "the rows outside folders at the top, then the folders", got: "another order")
            let rows: [(String, [String])] = [
                ("ZABBIX_TOKEN", []), ("radar-reports", ["prod", "radar-reports"]),
                ("primrose.landing", ["prod"]), ("primrose.app", ["prod"]),
                ("xyz.server1", ["prod", "xyz-bot, xyz-shop"]), ("xyz.server2", ["prod", "xyz-bot, xyz-shop +1"]),
                ("xyz.prod-mysql", ["prod", "xyz-bot"]),
            ]
            for (name, expected) in rows {
                let words = try rowWords(name, s, in: settings)
                try s.check(words == expected, "\(name): \(expected)", got: "\(words)")
                try requireRowLines(name, two: expected.count == 2, s, in: settings)
            }
            let primrose = try folderRow("primrose", s, in: settings).value ?? ""
            try s.check(primrose.hasSuffix(", Primrose"), "PRIMROSE bound to Primrose", got: primrose)
            let xyz = try folderRow("xyz", s, in: settings).value ?? ""
            try s.check(xyz == "expanded, 3", "XYZ naming no one", got: xyz)
            try s.check(!s.ui.showsText("not bound", in: settings), "no not bound in the list", got: "shown")
            let tip = try rowTip("radar-reports", s, in: settings)
            let reports = "SSH · 192.0.2.10 · production\nBound to radar-reports"
            try s.check(tip == reports, "the address and the project on hover", got: tip)
            let all = try rowTip("xyz.server2", s, in: settings)
            let three = "SSH · 198.51.100.5 · production\nBound to xyz-bot, xyz-shop, xyz-site"
            try s.check(all == three, "all three projects on hover", got: all)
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
            try s.check(words == ["prod", "also radar-reports"], "only what it adds", got: "\(words)")
            try requireRowLines("primrose.app", two: true, s, in: settings)
            let landing = try rowWords("primrose.landing", s, in: settings)
            try s.check(landing == ["prod"], "landing still says only prod", got: "\(landing)")
            try requireRowLines("primrose.landing", two: false, s, in: settings)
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
            try s.check(words == ["stage", "xyz-bot, xyz-shop +1"], "stage over its binding", got: "\(words)")
            let others = try rowWords("xyz.server1", s, in: settings)
            try s.check(others == ["prod", "xyz-bot, xyz-shop"], "server1 still prod", got: "\(others)")
        }
        await s.shot("list-staging", of: settings)
    }

    /// Says above the list that a connection of a kind this Drakkar doesn't know, as a newer one writes, is skipped;
    /// it has no row to pick or change, and a change of another connection leaves it in the file.
    static func skippedKind(
        _ s: ScenarioContext,
        settings: NSWindow,
        connections: ConnectionsStore,
        live: URL
    ) async throws {
        let skipped = SkippedConnection(name: "pigeon-post", kind: "carrier-pigeon")
        try await s.prepare("A newer Drakkar added pigeon-post of the kind carrier-pigeon to connections.json") {
            let data = try Data(contentsOf: live)
            var file = try s.found(try JSONSerialization.jsonObject(with: data) as? [String: Any], "connections.json")
            var list = file["connections"] as? [Any] ?? []
            list.append(["name": "pigeon-post", "kind": "carrier-pigeon", "loft": "roof"])
            file["connections"] = list
            try JSONSerialization.data(withJSONObject: file).write(to: live)
            await connections.refresh()
        }
        try await s.step("Look at the top of the page") {
        } expect: {
            try s.check(
                s.ui.showsText(skipped.sentence, in: settings),
                "pigeon-post said to be skipped",
                got: s.ui.accessibilityDump(of: settings)
            )
            try s.check(
                s.ui.accessibleButtons("pigeon-post", in: settings).isEmpty,
                "no row of pigeon-post",
                got: "one"
            )
        }
        await s.shot("list-skipped", of: settings)
        try await s.step("Click server1") {
            try s.user.press(try s.ui.accessibleButton("xyz.server1", in: settings))
        } expect: {
            try s.check(try connectionRow("xyz.server1", s, in: settings).isSelected, "server1 picked", got: "not")
        }
        try await s.step("Open Environment in its card") {
            try s.user.press(try s.ui.accessibleButton("Environment", in: settings))
        } expect: {
            _ = try s.ui.menuItem("staging", in: settings)
        }
        try await s.step("Choose staging") {
            try s.user.press(try s.ui.menuItem("staging", in: settings))
        } expect: {
            let environment = connections.entry(named: "xyz.server1")?.allowed?.environment
            try s.check(environment == .staging, "server1 in staging", got: "\(String(describing: environment))")
            let text = try String(contentsOf: live, encoding: .utf8)
            try s.check(text.contains("carrier-pigeon"), "pigeon-post still in connections.json", got: text)
            try s.check(s.ui.showsText(skipped.sentence, in: settings), "still said to be skipped", got: "gone")
        }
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

    /// The words of the row of `name` after its name: its environment, then the line under the name.
    static func rowWords(_ name: String, _ s: ScenarioContext, in window: NSWindow) throws -> [String] {
        let elements = s.ui.accessibleElements(in: window)
        let row = try connectionRow(name, s, in: window)
        guard let index = elements.firstIndex(where: { $0.object === row.object }) else { return [] }
        let inside = elements[(index + 1)...].prefix { $0.depth > row.depth }
        return Array(inside.filter { $0.role == .staticText }.map(\.name).dropFirst())
    }

    /// Checks that the row of `name` is on two lines or one: as tall as its kind, the second line under the name.
    static func requireRowLines(_ name: String, two: Bool, _ s: ScenarioContext, in window: NSWindow) throws {
        let row = try connectionRow(name, s, in: window)
        let height = row.object.accessibilityFrame?().height ?? 0
        let expected = two ? ConnectionsMetrics.lineRowHeight : ConnectionsMetrics.rowHeight
        try s.check(abs(height - expected) < 0.5, "\(name) \(expected) tall", got: "\(height)")
        guard two else { return }
        let elements = s.ui.accessibleElements(in: window)
        guard let index = elements.firstIndex(where: { $0.object === row.object }) else { return }
        let texts = elements[(index + 1)...].prefix { $0.depth > row.depth }.filter { $0.role == .staticText }
        let frames = texts.map { $0.object.accessibilityFrame?() ?? .zero }
        let lines = "\(name): a name, an environment and a line under the name"
        try s.check(frames.count == 3, lines, got: "\(frames.count) texts")
        let (title, caption) = (frames[0], frames[2])
        let start = "\(name): the line under the name at its start"
        try s.check(abs(caption.minX - title.minX) < 1, start, got: "at \(caption.minX), the name at \(title.minX)")
        // Screen coordinates run up: the line under the name ends below where the name starts.
        try s.check(caption.maxY <= title.minY + 0.5, "\(name): the line under the name", got: "beside it")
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
