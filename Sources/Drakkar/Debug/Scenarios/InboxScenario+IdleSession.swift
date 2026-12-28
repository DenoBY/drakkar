#if DEBUG
import DrakkarCore
import DrakkarServices
import DrakkarState
import Foundation

extension InboxScenario {
    static func idleSessionEnds(_ run: InboxRun) async throws {
        let (s, window) = (run.s, run.window)
        let item = try await run.selectRow(InboxSample.Title.report)
        let limit = try s.found(s.app.idleLimit, "the limit of the host for idle agents")
        let first = try run.session(of: item)
        let folder = try s.found(run.inbox.supportFolder, "the data folder")
        let files = AutomationSessionFolder(folder: folder).files(ofItem: item.id)
        func waitOutSeveralHostChecks() async throws { try await Task.sleep(for: .seconds(2)) }
        try await s.step("Click ×") {
            try s.user.press(try run.iconButton(InboxRun.backToCard))
        } expect: {
            _ = try run.iconButton("Back to terminal")
        }
        try await s.step("Click Back to terminal") {
            try s.user.press(try run.iconButton("Back to terminal"))
        } expect: {
            try s.requireTyping(into: first, in: window)
        }
        try await s.step("Let its time pass with the terminal in front: it stays") {
            limit.shorten()
            try await waitOutSeveralHostChecks()
        } expect: {
            try s.check(run.panes.pane(ofItem: item.id) === first, "the session alive", got: "gone")
            try s.requireTyping(into: first, in: window)
        }
        try await s.step("Type a word and click ×: the session stays for it") {
            s.user.type("later", in: window)
            try s.user.press(try run.iconButton(InboxRun.backToCard))
            try await waitOutSeveralHostChecks()
        } expect: {
            try s.check(first.hasUnsentText, "the word left in the terminal", got: "none")
            try s.check(run.panes.pane(ofItem: item.id) === first, "the session alive", got: "gone")
            _ = try run.iconButton("Back to terminal")
        }
        try await s.step("The word goes as a prompt and the agent answers: the session ends without a word") {
            run.send(.userPromptSubmit, from: first)
            run.send(.stop, from: first)
        } expect: {
            try s.check(run.panes.pane(ofItem: item.id) == nil, "the session ended", got: "alive")
            _ = try run.iconButton("Continue in terminal")
            try s.check(s.ui.labels("Session ended", in: window).isEmpty, "no notice", got: "“Session ended”")
            try s.check(run.inbox.item(item.id)?.archivedAt == nil, "the report in the Inbox", got: "in Archive")
            try s.check(
                !FileManager.default.fileExists(atPath: files.path(percentEncoded: false)),
                "its files gone",
                got: "there"
            )
        }
        await s.shot("inbox-session-idle-ended", of: window)
        limit.restore()
        try await s.step("Click Continue in terminal: the same session goes on", within: .seconds(30)) {
            try s.user.press(try run.iconButton("Continue in terminal"))
        } expect: {
            let pane = try run.session(of: item)
            try s.check(pane !== first, "a new terminal", got: "the one that ended")
            let text = try s.ui.screen(of: pane)
            try s.check(text.contains("Fake claude is ready"), "the stand-in up", got: text)
            try s.requireTyping(into: pane, in: window)
        }
        let record = s.root.url.appending(path: "resumed-arguments")
        try await s.step("Have the agent write down how it was started") {
            s.user.type("args \(record.path(percentEncoded: false))\n", in: window)
        } expect: {
            let text = try String(contentsOf: record, encoding: .utf8)
            let arguments = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let resumed = arguments.firstIndex(of: "--resume").map { arguments[$0 + 1] }
            try ScenarioCheckFailure.requireEqual(resumed, InboxSample.reportSession, "the session it resumes")
            try s.check(!arguments.contains("--fork-session"), "no fork", got: "\(arguments)")
        }
    }
}
#endif
