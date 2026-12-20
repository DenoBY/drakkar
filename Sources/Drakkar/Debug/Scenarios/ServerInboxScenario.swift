#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// The Inbox of this Mac and a server of the run's own in one list.
///
/// After Connect a server, an automation's report written on the server shows in the Inbox (⌘8) with the server's label
/// and its card names the server; Delete from its row's menu takes it off the server and Undo brings it back there;
/// with an item of this Mac beside it, the Machine filter shows one machine's items, then any; once the server stops
/// answering, the item stays as last read and its card says its actions come back when the server does.
enum ServerInboxScenario {
    static let title = "3 errors in the night logs"

    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Automations/InboxStore+Machines.swift",
            "Sources/DrakkarState/Automations/InboxStore+Delete.swift",
            "Sources/DrakkarState/Agents/AppStore+InboxServerAgents.swift",
            "Sources/DrakkarState/Notices/NoticeLedger.swift",
            "Sources/DrakkarUI/Inbox/InboxCard.swift",
            "Sources/DrakkarUI/Inbox/InboxCardHead.swift",
            "Sources/DrakkarUI/Inbox/InboxScreen.swift",
            "Sources/DrakkarMachineLink/PlaceMarks.swift",
            "Sources/DrakkarUI/Machines/MachineFilterMenu.swift",
        ),
        summary:
            "The Inbox of this Mac and a Docker server: a report written on the server shows in ⌘8 with its label and "
            + "a card naming it; Delete from the row's menu takes it off the server and Undo brings it back there; "
            + "with a report of this Mac beside it, the Machine filter lists Any, This Mac and dev-1 with their counts, "
            + "dev-1 leaves its item alone and Any brings both back; with the server offline the item stays, and its card says its actions come back when it's connected",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await inbox(on: server, s: s)
        }
    }

    private static func inbox(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Night logs",
            createdAt: Date(),
            title: title,
            body: "Three new errors overnight.",
            kind: .digest
        )
        try await s.prepare("The automation Night logs on \(server.name) leaves a digest in its Inbox") {
            try await HostInbox(client: client).write(item)
        }
        try await s.step("Press ⌘8: the server's item with its label", within: .seconds(30)) {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            try ScenarioCheckFailure.requireEqual(store.inbox.machine(of: item.id), hostId, "the item's machine")
            let label = UIProbe.subtree(try row(in: window, s: s)).compactMap { $0 as? MachineLabelView }.first
            try s.check(
                label?.isHidden == false && label?.name == server.name,
                "the label \(server.name) in its row",
                got: label.map { "\($0.name), hidden: \($0.isHidden)" } ?? "none"
            )
        }
        try await s.step("Click the item: its card names \(server.name) after its project") {
            try s.user.press(try row(in: window, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.inbox.selectedID, item.id, "the selection")
            let context = labels(in: window).first { $0.hasPrefix("Digest · Night logs") }
            try s.check(
                context?.contains(" · \(server.name) · ") == true,
                "the context line naming \(server.name)",
                got: context ?? "none"
            )
        }
        await s.shot("server-inbox-card", of: window)
        try await s.step("Right-click its row: its menu") {
            try s.user.rightClick(try row(in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Delete", in: window)
        }
        try await s.step("Choose Delete: it goes from \(server.name)") {
            try s.user.press(try s.ui.menuItem("Delete", in: window))
        } expect: {
            try s.check(store.inbox.item(item.id) == nil, "the item gone", got: "still listed")
            let left = await HostInbox(client: client).item(item.id)
            try s.check(left == nil, "its file gone from \(server.name)", got: "still there")
            _ = try s.notice("Deleted", saying: title, in: window)
        }
        try await s.step("Click Undo: it is back on \(server.name)", within: .seconds(30)) {
            let notice = try s.notice("Deleted", saying: title, in: window)
            try s.user.press(try s.ui.button("Undo", in: window, inside: notice))
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.inbox.machine(of: item.id), hostId, "the item's machine")
            let back = await HostInbox(client: client).item(item.id)
            try s.check(back != nil, "its file back on \(server.name)", got: "still gone")
        }
        try await filterByMachine(server, in: window, s: s)
        try await s.prepare("\(server.name) stops answering: its connections drop, the app's key is refused") {
            try await server.goOffline()
        }
        try await s.step("Click the item once \(server.name) is offline: its actions wait", within: .seconds(60)) {
            if store.inbox.selectedID != item.id { try s.user.press(try row(in: window, s: s)) }
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
            try s.check(store.inbox.item(item.id) != nil, "the item still listed", got: "gone")
            let line = labels(in: window).first { $0.hasPrefix("\(server.name) is offline since") }
            try s.check(
                line?.hasSuffix(": Continue in terminal, Archive and Delete come back when it's connected.") == true,
                "the line saying when its actions come back",
                got: line ?? "none"
            )
        }
        await s.shot("server-inbox-offline", of: window)
        try await s.prepare("\(server.name) lets the app's key in again") {
            try await server.comeBack()
        }
    }

    /// A report of this Mac beside the server's: the Machine filter shows a machine's items, then any.
    private static func filterByMachine(_ server: ScenarioServer, in window: NSWindow, s: ScenarioContext) async throws
    {
        let store = s.app.store
        let local = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Morning check",
            createdAt: Date(),
            title: localTitle,
            body: "All quiet.",
            kind: .digest
        )
        try await s.prepare("The automation Morning check on this Mac leaves a digest in its Inbox") {
            try await HostInbox(client: store.machines.thisMac.client).write(local)
        }
        try await s.step("Look at the Inbox: both items and the Machine filter", within: .seconds(30)) {
        } expect: {
            _ = try row(titled: localTitle, in: window, s: s)
            _ = try row(in: window, s: s)
            let chip = try machineChip(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(chip.accessibilityValue() as? String, "Any", "the filter")
        }
        try await s.step("Click Machine") {
            try s.user.press(try machineChip(in: window, s: s))
        } expect: {
            for name in ["Any", "This Mac", server.name] { _ = try s.ui.menuItem(name, in: window) }
        }
        await s.shot("server-inbox-machines", of: window)
        try await s.step("Click \(server.name): its item alone") {
            try s.user.press(try s.ui.menuItem(server.name, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try machineChip(in: window, s: s).accessibilityValue() as? String,
                server.name,
                "the filter"
            )
            _ = try row(in: window, s: s)
            try s.check(
                (try? row(titled: localTitle, in: window, s: s)) == nil,
                "this Mac's item filtered out",
                got: "still listed"
            )
        }
        try await s.step("Click Machine again") {
            try s.user.press(try machineChip(in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Any", in: window)
        }
        try await s.step("Click Any: both items back") {
            try s.user.press(try s.ui.menuItem("Any", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try machineChip(in: window, s: s).accessibilityValue() as? String,
                "Any",
                "the filter"
            )
            _ = try row(titled: localTitle, in: window, s: s)
            _ = try row(in: window, s: s)
        }
    }

    private static let localTitle = "Morning check passed"

    /// The Machine filter of the Inbox list.
    private static func machineChip(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        let found = s.ui.views(in: window).first {
            $0.accessibilityRole() == .popUpButton && $0.accessibilityLabel() == "Machine" && UIProbe.isOnScreen($0)
        }
        return try s.found(found, "the Machine filter")
    }

    /// The server's item's row in the Inbox list.
    private static func row(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        try row(titled: title, in: window, s: s)
    }

    /// The row of the item titled `title` in the Inbox list.
    private static func row(titled title: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> NSView
    {
        let found = s.ui.views(in: window).first {
            $0.isAccessibilityElement() && $0.accessibilityRole() == .button && $0.accessibilityLabel() == title
                && UIProbe.isOnScreen($0)
        }
        return try s.found(found, "the row “\(title)”")
    }

    private static func texts(of view: NSView) -> [String] {
        UIProbe.subtree(view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private static func labels(in window: NSWindow) -> [String] {
        texts(of: window.contentView ?? NSView())
    }
}
#endif
