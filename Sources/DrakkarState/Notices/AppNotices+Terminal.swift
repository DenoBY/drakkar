import Foundation

/// What programs in terminals tell: OSC 9 and 777 notifications, the bell, the end of a long command.
extension AppNotices {
    /// How many characters of a terminal notification's title or text a notice shows; the rest is cut.
    static let terminalNoticeLimit = 200

    /// Tells the user what a program in `pane` asked to be notified of (OSC 9 or 777).
    ///
    /// An agent's pane tells nothing: its own state reaches the user as the agent's notice. A notice of the tab
    /// the user looks at goes only to the history, not missed; repeats join it ×N, and only a new one plays a
    /// sound or posts a macOS banner.
    ///
    /// - Parameters:
    ///   - pane: The pane whose program asked.
    ///   - project: The project of `pane`.
    ///   - title: The title the program gave; OSC 9 gives none.
    ///   - body: The text the program gave.
    package func terminalNotified(pane: PaneModel, in project: ProjectStore, title: String, body: String) {
        guard !pane.kind.isAgent, let tab = project.tab(of: pane) else { return }
        var title = Self.terminalNoticeText(title)
        var body = Self.terminalNoticeText(body)
        if title.isEmpty { (title, body) = (body, "") }
        guard !title.isEmpty else { return }
        noticeCenter.post(
            .terminal(title: title, body: body),
            category: .terminal,
            from: project.noticeSource(of: tab),
            in: noticeWindow(for: project),
            seen: appWindows.isVisible(tab, in: project)
        )
    }

    /// Tells the user that a command of a plain shell tab out of sight ended after a run of at least
    /// ``FinishedCommand/longRun``: `npm run build finished in 2m 14s`, or `failed` with its exit code.
    ///
    /// A tab with an agent tells nothing: the agent's own state reaches the user. Nor does a tab the user looks at.
    ///
    /// - Parameters:
    ///   - pane: The shell pane whose command ended.
    ///   - project: The project of `pane`.
    ///   - exitCode: The command's exit status; `nil` when the shell did not tell it.
    ///   - duration: How long the command ran.
    package func commandFinished(in pane: PaneModel, of project: ProjectStore, exitCode: Int?, duration: Duration) {
        guard duration >= FinishedCommand.longRun, pane.kind == .shell, let tab = project.tab(of: pane),
            !tab.orderedPanes.contains(where: { $0.kind.isAgent }), !appWindows.isVisible(tab, in: project)
        else { return }
        // Shell integration titles the tab with the command line as it starts and with the folder only after it
        // tells the end.
        let command = Self.terminalNoticeText(pane.terminalTitle)
        let finished = FinishedCommand(
            command: command.isEmpty ? "A command" : command,
            exitCode: exitCode,
            duration: duration
        )
        noticeCenter.post(
            .command(finished),
            category: .terminal,
            from: project.noticeSource(of: tab),
            in: noticeWindow(for: project)
        )
    }

    /// Answers a program ringing the terminal bell with the terminal category's sound; an agent's pane rings
    /// nothing, its own state has a sound.
    package func terminalRang(in pane: PaneModel) {
        guard !pane.kind.isAgent else { return }
        noticeCenter.ringBell()
    }

    /// `text` without the blanks around it, cut to ``terminalNoticeLimit`` characters.
    private static func terminalNoticeText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > terminalNoticeLimit else { return trimmed }
        return trimmed.prefix(terminalNoticeLimit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
