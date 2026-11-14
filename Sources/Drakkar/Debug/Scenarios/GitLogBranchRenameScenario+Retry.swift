#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Retry on origin of a rename origin refused: a `pre-receive` hook of the bare origin refuses every push.
extension GitLogBranchRenameScenario {
    /// The new name of `basket` while origin refuses.
    static let trolley = "trolley"
    /// Where `trolley` is moved aside in a terminal, so that a Retry finds it gone.
    static let trolleyAside = "trolley-aside"
    /// What git answers when the origin's hook refuses a push.
    static let refusal = "The remote refused the push: origin takes no pushes"

    /// Renames `basket` to `trolley` while origin's hook refuses, then walks Retry on origin.
    ///
    /// The notice is yellow, here only, with git's answer in red and Retry on origin. A Retry while origin still
    /// refuses tells it again in a new notice; one after the branch was renamed in a terminal does nothing and says
    /// why in red, its Retry back; one after the hook is gone, from the bell's history, renames the branch on origin.
    static func retryOnOrigin(repo: URL, origin: URL, window: NSWindow, s: ScenarioContext) async throws {
        let hook = origin.appending(path: "hooks/pre-receive")
        try await s.prepare("The bare origin's pre-receive hook refuses every push") {
            let script = "#!/bin/sh\necho \"origin takes no pushes\" >&2\nexit 1\n"
            try s.disk.write(script, to: "hooks/pre-receive", in: origin)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        }
        try await renameRefused(repo: repo, origin: origin, window: window, s: s)
        try await retryRefusedAgain(repo: repo, origin: origin, window: window, s: s)
        try await retryAfterRenamedElsewhere(repo: repo, origin: origin, window: window, s: s)
        try await s.prepare("Rename \(trolleyAside) back to \(trolley) in a terminal; drop the origin's hook") {
            _ = try await s.disk.git(["branch", "-m", trolleyAside, trolley], in: repo)
            try FileManager.default.removeItem(at: hook)
        }
        try await retryFromHistory(repo: repo, origin: origin, window: window, s: s)
    }

    /// Rename… of `basket` from the Git log to `trolley` with Rename on origin too: origin refuses.
    private static func renameRefused(repo: URL, origin: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Right-click \(basket) in the branch tree") {
            try s.user.rightClick(try GitLogBranchDeleteScenario.treeRow(basket, in: window, s: s))
        } expect: {
            let rename = try s.ui.menuItem("Rename…", in: window)
            try s.check(rename.isAccessibilityEnabled(), "Rename… enabled", got: "disabled")
        }
        try await s.step("Click Rename…") {
            try s.user.press(try s.ui.menuItem("Rename…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Rename branch", in: window)
            let field = try s.found(window.firstResponder as? NSTextView, "the name field focused")
            try ScenarioCheckFailure.requireEqual(field.string, basket, "the name field")
            let box = try s.ui.checkbox("Rename on origin too", in: window, inside: dialog)
            try s.check(box.isOn, "Rename on origin too ticked", got: "unticked")
        }
        try await s.step("Press ⌘A and type \(trolley)") {
            try s.user.press("a", .command, in: window)
            s.user.type(trolley, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog("Rename branch", in: window)
            let rename = try s.ui.button("Rename", in: window, inside: dialog)
            try s.check(rename.isEnabled, "Rename enabled", got: "disabled")
        }

        var refused: NoticeFace?
        try await s.step("Press ⌘↵ to rename: origin refuses") {
            try s.user.press("\r", .command, in: window)
        } expect: {
            try s.check(s.ui.dialog("Rename branch", in: window) == nil, "the dialog closed", got: "open")
            let local = try await s.disk.branches(of: repo)
            try s.check(
                local.contains(trolley) && !local.contains(basket),
                "\(trolley) here, \(basket) gone",
                got: local.joined(separator: ", ")
            )
            try await requireOrigin(origin, has: basket, not: trolley, s: s)
            let upstream = try? await s.disk.git(["rev-parse", "--abbrev-ref", "\(trolley)@{upstream}"], in: repo)
            try ScenarioCheckFailure.requireEqual(upstream, "origin/\(basket)", "the upstream of \(trolley)")
            if refused == nil { refused = (try? s.notice(refusedTitle, in: window))?.face }
            let face = try s.found(refused, "the notice “\(refusedTitle)”")
            try requireRefused(face)
        }
        await s.shot("rename-refused-notice", of: window)
    }

    /// Retry on origin in the stack while the hook still refuses: a new yellow notice with its own Retry.
    private static func retryRefusedAgain(repo: URL, origin: URL, window: NSWindow, s: ScenarioContext) async throws {
        var again: NoticeFace?
        try await s.step("Click Retry on origin: origin refuses again") {
            let notice = try s.notice(refusedTitle, in: window)
            try s.user.press(try s.ui.button("Retry on origin", in: window, inside: notice))
        } expect: {
            // The first notice went to the history with its Retry spent; the new one has a Retry of its own.
            let spent = s.app.store.noticeCenter.history.contains { notice in
                guard case .branchRenamed = notice.content else { return false }
                return notice.actionWork == .done
            }
            try s.check(spent, "the first notice in the history, its Retry spent", got: "not there")
            if again == nil { again = retryingNotice(in: window, s: s)?.face }
            try requireRefused(try s.found(again, "a new notice “\(refusedTitle)” with Retry on origin"))
            try await requireOrigin(origin, has: basket, not: trolley, s: s)
        }
    }

    /// Retry on origin after `trolley` was renamed in a terminal: it does nothing on origin and says why in red;
    /// the history's row gets its Retry back.
    private static func retryAfterRenamedElsewhere(repo: URL, origin: URL, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.prepare("Rename \(trolley) to \(trolleyAside) in a terminal") {
            _ = try await s.disk.git(["branch", "-m", trolley, trolleyAside], in: repo)
        }
        try await s.step("Leave the notice unanswered until it goes", within: .seconds(20)) {
        } expect: {
            try s.check((try? s.notice(refusedTitle, in: window)) == nil, "the notice gone", got: "still there")
        }
        try await openHistory(window: window, s: s)
        try await s.step("Click Retry on origin in the history: \(trolley) is gone") {
            try s.user.press(try s.ui.button("Retry on origin", in: window, inside: try liveRow(in: window, s: s)))
        } expect: {
            let why = "\(trolley) was renamed or deleted since. Nothing was done on origin."
            let notice = try s.notice("Not renamed on origin", in: window)
            try ScenarioCheckFailure.requireEqual(notice.face.mark, .dot(.error), "the notice's dot")
            try s.check(s.noticeTells(why, in: window), "the notice saying “\(why)”", got: notice.face.text ?? "")
            _ = try s.ui.button("Retry on origin", in: window, inside: try liveRow(in: window, s: s))
            try await requireOrigin(origin, has: basket, not: trolley, s: s)
        }
        await s.shot("retry-not-renamed", of: window)
    }

    /// Retry on origin from the bell's history once the hook is gone: `Retrying…` while it runs, then origin has
    /// the new name only and the branch tracks it.
    private static func retryFromHistory(repo: URL, origin: URL, window: NSWindow, s: ScenarioContext) async throws {
        var retrying = false
        var renamed = false
        try await s.step("Click Retry on origin in the history: origin takes it now") {
            try s.user.press(try s.ui.button("Retry on origin", in: window, inside: try liveRow(in: window, s: s)))
        } expect: {
            let rows = NotificationsScenario.historyRows(in: window, s: s)
            if rows.contains(where: { GitLogBranchDeleteScenario.texts(in: $0).contains("Retrying…") }) {
                retrying = true
            }
            try await requireOrigin(origin, has: trolley, not: basket, s: s)
            let upstream = try? await s.disk.git(["rev-parse", "--abbrev-ref", "\(trolley)@{upstream}"], in: repo)
            try ScenarioCheckFailure.requireEqual(upstream, "origin/\(trolley)", "the upstream of \(trolley)")
            if s.noticeTells("Was \(basket) · here and on origin", in: window) { renamed = true }
            try s.check(renamed, "the notice “Renamed to \(trolley)”", got: "none yet")
            _ = try s.notice("Renamed to \(trolley)", in: window)
            try s.check(
                (try? liveRow(in: window, s: s)) == nil,
                "no Retry on origin left in the history",
                got: "still there"
            )
        }
        if !retrying { s.note("“Retrying…” went by before a check saw it; the outcome is checked") }
        await s.shot("retried-notice", of: window)

        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(
                NotificationsScenario.historyRows(in: window, s: s).isEmpty,
                "the history closed",
                got: "still open"
            )
        }
    }

    // MARK: - Helpers

    /// The title of the notice of a rename origin refused.
    private static var refusedTitle: String { "Renamed to \(trolley) here only" }

    /// Fails unless `face` tells the rename origin refused: a yellow dot, origin still has the old name, the hook's
    /// answer in red and Retry on origin.
    private static func requireRefused(_ face: NoticeFace) throws {
        try ScenarioCheckFailure.requireEqual(face.mark, .dot(.waiting), "the notice's dot")
        let text = "Was \(basket) · origin still has \(basket)"
        try ScenarioCheckFailure.requireEqual(face.text, text, "the notice's text")
        try ScenarioCheckFailure.requireEqual(face.alert, refusal, "git's answer in red")
        let links = face.links.compactMap { item -> String? in
            if case .link(let action, _) = item { action.title } else { nil }
        }
        try ScenarioCheckFailure.requireEqual(links, ["Retry on origin"], "the notice's links")
    }

    /// The notice in the stack titled ``refusedTitle`` whose Retry on origin is there, not fading out.
    private static func retryingNotice(in window: NSWindow, s: ScenarioContext) -> NoticeView? {
        s.ui.views(in: window).compactMap { $0 as? NoticeView }.first { notice in
            !notice.isLeaving && GitLogBranchDeleteScenario.texts(in: notice).contains(refusedTitle)
                && (try? s.ui.button("Retry on origin", in: window, inside: notice)) != nil
        }
    }

    /// Clicks the bell; the history lists the refused renames.
    private static func openHistory(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the bell") {
            try s.user.press(try NotificationsScenario.bell(in: window, s: s))
        } expect: {
            _ = try liveRow(in: window, s: s)
        }
    }

    /// The row of the open history titled ``refusedTitle`` whose Retry on origin is still there.
    private static func liveRow(in window: NSWindow, s: ScenarioContext) throws -> NoticeView {
        let row = NotificationsScenario.historyRows(in: window, s: s).first { row in
            let texts = GitLogBranchDeleteScenario.texts(in: row)
            return texts.contains(refusedTitle)
                && (try? s.ui.button("Retry on origin", in: window, inside: row)) != nil
        }
        return try s.found(row, "a row “\(refusedTitle)” with Retry on origin in the history")
    }

    /// Fails unless the bare origin has the branch `kept` and not `gone`.
    private static func requireOrigin(_ origin: URL, has kept: String, not gone: String, s: ScenarioContext)
        async throws
    {
        let remote = try await s.disk.branches(of: origin)
        try s.check(
            remote.contains(kept) && !remote.contains(gone),
            "\(kept) on the bare origin, no \(gone) there",
            got: remote.joined(separator: ", ")
        )
    }
}
#endif
