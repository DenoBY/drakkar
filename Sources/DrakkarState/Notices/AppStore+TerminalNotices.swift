import DrakkarCore
import Foundation

extension AppStore {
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
            seen: isVisible(tab, in: project)
        )
    }

    /// `text` without the blanks around it, cut to ``terminalNoticeLimit`` characters.
    private static func terminalNoticeText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > terminalNoticeLimit else { return trimmed }
        return trimmed.prefix(terminalNoticeLimit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
