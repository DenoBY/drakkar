import DrakkarCore
import DrakkarModel
import Foundation
import Observation

/// What a move sheet shows: a workspace's or an automation's way to another machine, before and while it goes.
///
/// The models compute it from facts; the one view draws every move the same way.
package struct MoveSheet: Equatable {
    /// A line of what moves: `Branch fix-reattach   3 commits not in origin`.
    package struct Line: Equatable {
        /// The icon before the title, by what the line moves.
        package enum Mark: Hashable, Sendable {
            case stop, clone, branch, changes, automation
        }

        package var icon: Mark?
        /// The agent whose mark takes the place of the icon.
        package var agent: AgentKind?
        package var title: String
        package var detail: String
        /// Muted after the detail: `+1 in history`.
        package var extra: String?

        package init(
            _ title: String,
            icon: Mark? = nil,
            agent: AgentKind? = nil,
            detail: String = "",
            extra: String? = nil
        ) {
            self.title = title
            self.icon = icon
            self.agent = agent
            self.detail = detail
            self.extra = extra
        }
    }

    /// What only the user can solve, in red over the list: no room, an offline machine, no sign-in.
    package struct Blocker: Equatable {
        package var text: String
        package var link: String?
        /// What to run in a terminal to solve it, in the command block under the strip.
        package var command: String?
        /// What the link does besides, muted under the strip.
        package var note: String?

        package init(text: String, link: String? = nil, command: String? = nil, note: String? = nil) {
            self.text = text
            self.link = link
            self.command = command
            self.note = note
        }
    }

    /// Why the move stopped: the reason, the output with Copy, what stays.
    package struct Problem: Equatable {
        package var reason: String
        package var output: String?
        package var after: String?
        /// In the red box of the dialogs instead of under the steps.
        package var boxed = false
    }

    package struct Button: Equatable {
        package enum Kind: Equatable {
            case primary, secondary, plain
        }

        package var title: String
        package var kind: Kind
        package var isEnabled = true
        package var action: MoveSheetAction
    }

    /// `Move fix-reattach`.
    package var title: String
    /// `This Mac → dev-1`.
    package var route: String
    /// A paragraph under the title: what moves with an automation.
    package var intro: String?
    /// `Moves to dev-1`, over the lines.
    package var heading: String?
    package var lines: [Line] = []
    package var blocker: Blocker?
    /// The risk the user takes, after a yellow dot: secrets in the Copy files.
    package var warnings: [String] = []
    /// A box ticked under the list: `Run setup on dev-1: uv sync`.
    package var check: (title: String, isOn: Bool)?
    /// The steps while it goes.
    package var steps: [InstallItem] = []
    package var problem: Problem?
    /// Under the steps: what happens next.
    package var note: String?
    /// Left in the footer, mono: `Cancel works until Switch`.
    package var footnote: String?
    /// Left in the footer, a link: `Other ways to add drakkar…`.
    package var link: String?
    package var hints: [KeyHint] = []
    package var buttons: [Button] = []

    package init(title: String, route: String) {
        self.title = title
        self.route = route
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.route == rhs.route && lhs.intro == rhs.intro && lhs.heading == rhs.heading
            && lhs.lines == rhs.lines && lhs.blocker == rhs.blocker && lhs.warnings == rhs.warnings
            && lhs.check?.title == rhs.check?.title && lhs.check?.isOn == rhs.check?.isOn && lhs.steps == rhs.steps
            && lhs.problem == rhs.problem && lhs.note == rhs.note && lhs.footnote == rhs.footnote
            && lhs.link == rhs.link && lhs.hints == rhs.hints && lhs.buttons == rhs.buttons
    }

    /// The button that does the sheet's main thing, `nil` when there is none to press.
    package var primary: Button? { buttons.first { $0.kind == .primary } }
}

/// What a press in a move sheet asks.
package enum MoveSheetAction: Hashable, Sendable {
    case cancel
    case close
    case confirm
    case retry
    /// The footer's link.
    case link
    /// The link of the red strip.
    case blockerLink
    case toggleCheck
}

/// A model a move sheet draws.
@MainActor
package protocol MoveSheetModel: AnyObject, Observable {
    var sheet: MoveSheet { get }
    func press(_ action: MoveSheetAction)
}
