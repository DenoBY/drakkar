#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

extension AutomationsSettingsScenario {
    /// A secret the automation takes that is not in Connections: the status says only failed, without the next run, a
    /// red dot on Tools names it, and its group comes first by the connection's name, marked missing, with Add
    /// connection… filled in with it; unticking the group lets the automation go on.
    static func missingConnection(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        let secret = "SELF_ZABBIX_TOKEN"
        let tool = AutomationToolName.secret(secret).name
        let note = "Not in Connections, so this automation doesn’t run. Untick it, or add it again:"
        func toolsHint() throws(ScenarioCheckFailure) -> String {
            let section = try s.found(s.ui.accessibleButtons("Tools", in: settings).last, "the section Tools")
            return (section.object.accessibilityHelp?() ?? nil) ?? ""
        }
        try await s.prepare("The automation takes \(secret), which is not in Connections") {
            let entry = try s.found(automations.entry(slug: slug), "the automation’s row")
            var automation = try s.found(entry.automation, "the automation")
            automation.tools.append(tool)
            _ = try await automations.edit(slug, shown: entry.hash, edits: [.settings(automation)])
        }
        try await s.step("Click General") {
            try s.user.press(try s.found(s.ui.accessibleButtons("General", in: settings).last, "the section General"))
        } expect: {
            try s.check(s.ui.showsText("failed", in: settings), "“failed”", got: "not said")
            try s.check(!s.ui.showsText(startingWith: "· next", in: settings), "no next run", got: "still said")
            try ScenarioCheckFailure.requireEqual(try toolsHint(), "\(secret) is missing", "the tooltip of Tools")
        }
        await s.shot("general-missing", of: settings)
        try await s.step("Click Tools") {
            try s.user.press(try s.found(s.ui.accessibleButtons("Tools", in: settings).last, "the section Tools"))
        } expect: {
            let group = try s.ui.accessibleSwitch(secret, in: settings)
            try ScenarioCheckFailure.requireEqual(group.name, "\(secret), missing", "the group’s words")
            try s.check(s.ui.showsText(note, in: settings), "why under it", got: "not said")
            try s.check(!s.ui.showsText(tool, in: settings), "no row \(tool)", got: "still there")
            let first = try s.found(group.object.accessibilityFrame?(), "the frame of \(secret)")
            let logs = try s.ui.accessibleSwitch("logs", in: settings)
            let next = try s.found(logs.object.accessibilityFrame?(), "the frame of logs")
            try s.check(first.minY > next.maxY, "\(secret) above logs", got: "\(first) and \(next)")
        }
        await s.shot("tools-missing", of: settings)
        try await s.step("Click Add connection… under it") {
            let links = s.ui.accessibleButtons("Add connection…", in: settings)
            try s.user.press(try s.found(links.count > 1 ? links.last : nil, "the link under \(secret)"))
        } expect: {
            let dialog = try s.ui.requireDialog("Add connection", in: settings)
            let fields = UIProbe.subtree(dialog).compactMap { $0 as? NSTextField }.filter {
                !$0.isHiddenOrHasHiddenAncestor
            }
            let names = fields.map(\.stringValue)
            try s.check(names.contains(secret), "the name \(secret) filled in", got: "\(names)")
        }
        await s.shot("tools-missing-add", of: settings)
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.button("Cancel", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Add connection", in: settings) == nil, "the dialog closed", got: "still up")
        }
        try await s.step("Click the box of \(secret)") {
            try s.user.press(try s.ui.accessibleSwitch(secret, in: settings))
        } expect: {
            let tools = try s.found(automations.entry(slug: slug)?.automation?.tools, "the automation’s tools")
            try s.check(!tools.contains(tool), "\(tool) off", got: "\(tools)")
            try s.check(!s.ui.showsText(note, in: settings), "the group gone", got: "still there")
            try s.check(!s.ui.showsText("failed", in: settings), "“failed” gone", got: "still said")
            try s.check(s.ui.showsText(startingWith: "· next", in: settings), "the next run back", got: "not said")
            try ScenarioCheckFailure.requireEqual(try toolsHint(), "", "the tooltip of Tools")
        }
    }
}
#endif
