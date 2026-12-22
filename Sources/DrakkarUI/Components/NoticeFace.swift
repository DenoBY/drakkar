import AppKit
import DrakkarModel
import DrakkarState

/// What stands before a notice's title: what happened.
package enum NoticeMark: Equatable {
    /// A status dot: an outcome, such as yellow for needs you, green for done, red for an error.
    case dot(DotStyle)
    /// A status dot that fades out and in: something runs now.
    case pulsingDot(DotStyle)
    /// An agent's mark, such as claude's `✻`, in its colour: a change the agent made to the project.
    case agent(AgentKind)
    /// `>_`: a program in a terminal asked for the notification.
    case terminal
}

/// A link of a notice: `Undo`, `Go to tab`, `Install in terminal`.
package struct NoticeAction {
    /// How long a link works and where it goes.
    package enum Role: Equatable {
        /// Undo or Retry: works while the notice's actions are live; a history row shows the time left.
        case undo
        /// Changes something, such as Allow or Erase anyway: works while the notice's actions are live.
        case change
        /// Leads somewhere, such as Show or Go to tab: works while there is somewhere to go, and closes the
        /// history it was clicked in.
        case open
    }

    package var title: String
    package var toolTip: String?
    package var role: Role
    /// Runs when the link is clicked.
    package var run: () -> Void
    /// The words in its place while the work it started goes on, such as `Retrying…`; `nil` for a link whose
    /// work is over at the click.
    package var runningTitle: String?
    /// True for a link shown only while the notice's title is drawn uncut, such as Allow, which approves the
    /// command the title shows.
    package var needsWholeTitle = false
    /// Runs in place of ``run`` with the notice the link was clicked on, for a popover that stands over it.
    package var runOver: ((NSView) -> Void)?

    package init(_ title: String, role: Role, toolTip: String? = nil, run: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.toolTip = toolTip
        self.run = run
    }
}

/// An item of a notice's row of links.
package enum NoticeLinkItem {
    /// A link, with the time its Undo or Retry has left, `1:52`, on a history row.
    case link(NoticeAction, timeLeft: String? = nil)
    /// Muted words in place of a link that ran, such as `Undone`.
    case note(String)
}

/// Everything a notice shows: the presenter makes it from a notice of the center, the notice view draws it.
package struct NoticeFace {
    package var mark: NoticeMark
    package var title: String
    /// How many events joined in it: `×5` after the title; one shows no count.
    package var count = 1
    /// The project the notice comes from; a history row leaves it to its group's header.
    package var project: String?
    /// The server it comes from, its label after the title; `nil` on this Mac.
    package var machine: MachineSummary?
    /// The tab, or the part of the project, it comes from: `fix-reattach`, `Git log`.
    package var tab: String?
    /// A command it names, in the monospaced font between the place and the text: `npm ci` of `npm ci exited
    /// with 1`.
    package var code: String?
    /// What it tells, in muted text after the place; wraps onto up to ``textLines`` lines.
    package var text: String?
    /// True when the text is a command, path or tool, set in the monospaced font.
    package var textIsCode = false
    /// Lines the text wraps onto at most: three, or as many as a report has, a line per project.
    package var textLines = NoticeFace.defaultTextLines
    /// Muted words at the right end of the text's first line, such as `+1 more` after a cut list.
    package var textMore: String?
    /// Red lines under the text, such as what git refused, a line each; never cut.
    package var alert: String?
    /// The row of links under the text; none, no row.
    package var links: [NoticeLinkItem] = []
    /// Shown when the pointer rests on the notice.
    package var toolTip: String?
    /// Runs on a click on the notice away from its links, such as showing the project it is about.
    package var onClick: (() -> Void)?

    /// Lines a notice's text wraps onto unless it says otherwise.
    package static let defaultTextLines = 3

    package init(mark: NoticeMark, title: String, text: String? = nil) {
        self.mark = mark
        self.title = title
        self.text = text
    }

    package init(mark: NoticeMark, _ words: NoticeWords) {
        self.init(mark: mark, title: words.title, text: words.text)
        code = words.code
        alert = words.alert
    }

    /// The links that run something, without the notes.
    package var actions: [NoticeAction] {
        links.compactMap { item in
            if case .link(let action, _) = item { action } else { nil }
        }
    }

    /// What the face draws, without what it runs: two faces that look the same keep their view.
    var look: [String] {
        var parts = [
            "\(mark)", title, "\(count)", project ?? "", tab ?? "", code ?? "", text ?? "", "\(textIsCode)",
            "\(textLines)", textMore ?? "",
            alert ?? "", toolTip ?? "", "\(onClick != nil)",
        ]
        for item in links {
            switch item {
            case .link(let action, let left):
                parts += ["link", action.title, action.toolTip ?? "", left ?? "", "\(action.needsWholeTitle)"]
            case .note(let words): parts += ["note", words]
            }
        }
        return parts
    }
}
