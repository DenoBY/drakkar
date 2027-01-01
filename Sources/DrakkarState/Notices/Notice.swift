import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// Where a notice comes from: a tab of a project, a project, or Drakkar itself.
package struct NoticeSource: Sendable, Hashable {
    /// Root of the project; `nil` for Drakkar itself, which the history groups under APP.
    package var project: URL?
    /// The project's name as the notice shows it.
    package var projectName: String?
    /// The tab; `nil` for a notice of the whole project or of Drakkar.
    package var tab: UUID?
    /// The tab's title as the notice shows it, kept for the history after the tab closes.
    package var tabTitle: String?
    /// The agent of the tab, whose name a burst of its changes takes.
    package var agent: AgentKind?
    /// True for a notice of a Scratch tab, which is of no project: its link opens the window, on the tab while there
    /// is one.
    package private(set) var isScratch = false

    package init(
        project: URL? = nil,
        projectName: String? = nil,
        tab: UUID? = nil,
        tabTitle: String? = nil,
        agent: AgentKind? = nil
    ) {
        self.project = project
        self.projectName = projectName
        self.tab = tab
        self.tabTitle = tabTitle
        self.agent = agent
    }

    /// Drakkar itself: the hook server, updates, Settings.
    package static let app = NoticeSource()

    /// What stood for the Scratch window before it had tabs: a macOS banner of a Drakkar of then brings back only this.
    package static let scratchTab = UUID(
        uuid: (0x5C, 0x7A, 0x1E, 0x90, 0x3B, 0xD4, 0x4F, 0x62, 0x9A, 0x11, 0xC8, 0x2E, 0x70, 0x4D, 0xB6, 0x35)
    )

    /// The source of a notice of the Scratch tab `tab`, called `title`, whose agent is `agent`; without them, of a tab
    /// that closed meanwhile.
    package static func scratch(agent: AgentKind, tab: UUID?, title: String?) -> NoticeSource {
        var source = NoticeSource(projectName: ScratchStore.name, tab: tab, tabTitle: title, agent: agent)
        source.isScratch = true
        return source
    }

    /// What tells sources apart when notices join: the tab, else the project, else Drakkar.
    var key: String {
        if let tab { return "tab:\(tab.uuidString)" }
        if let project { return "project:\(PathKey.normalized(project))" }
        if isScratch { return "scratch" }
        return "app"
    }
}

/// The window whose stack shows a notice.
package enum NoticeWindow: Sendable, Hashable {
    /// A project window, by ``WindowModel/id``.
    case project(UUID)
    /// The Settings window.
    case settings
    /// The Welcome window.
    case welcome
}

/// How long a notice stays in the stack.
package enum NoticeLifetime: Sendable, Hashable {
    /// Eight seconds.
    case standard
    /// Three seconds: a reply to the user's own action, such as Copied.
    case reply

    /// The time on the timer.
    var duration: Duration {
        switch self {
        case .standard: .seconds(8)
        case .reply: .seconds(3)
        }
    }
}

/// Why a notice left the stack.
package enum NoticeDismissal: Sendable, Hashable {
    /// The user closed it with ×.
    case closed
    /// The user clicked one of its actions.
    case acted
    /// Its timer ran out.
    case expired
    /// A fourth notice in the window pushed it out.
    case overflowed
    /// A newer notice of the same thing took its place, such as the agent's next state.
    case replaced
    /// The user opened its tab.
    case seen
}

/// A problem that stays until it is solved: it turns the bell red and is pinned on top of the history.
package enum NoticeProblem: Sendable, Hashable, Identifiable {
    /// The hook server lost its port: no statuses; Restart listening solves it.
    /// `agent` is the agent it speaks of, `nil` when agents of several kinds run.
    case hookServerLost(agent: AgentKind?)
    /// The teardown of a deleted workspace failed at the purge: the entry waits in the trash for Run
    /// teardown again or Erase anyway.
    case teardownFailed(TrashedWorktree)
    /// A shared line changed on several machines waits for the user to choose whose version stays.
    case sharedFilesConflict(SharedFilesConflict)
    /// A machine's sign-in to a connection's MCP server expired: Sign in… opens the browser.
    case connectionSignInExpired(ConnectionSignInKey)

    package var id: String {
        switch self {
        case .hookServerLost: "hook-server"
        case .teardownFailed(let entry): "teardown:\(entry.recordFile.path(percentEncoded: false))"
        case .sharedFilesConflict(let conflict): conflict.id
        case .connectionSignInExpired(let key): "sign-in:\(key.connection)@\(key.machine.name)"
        }
    }
}

/// What the app does for a notice the center took: State never plays sounds or posts banners itself.
package enum NoticeEffect: Sendable, Hashable {
    /// Plays the sound of a notice the window shows.
    case sound(NotificationSound)
    /// Posts a macOS banner of the notice, which plays `sound`.
    case banner(Notice, sound: NotificationSound)
}

/// The app around the center: the unsolved problems and whether an action still has something to act on, which it
/// reads; the sounds, banners and answers, which it hands over.
@MainActor
package protocol NoticeDomain: AnyObject {
    /// The problems unsolved now, read from the app's state, so they go once solved.
    var noticeProblems: [NoticeProblem] { get }
    /// Whether devices paired with this Mac may tell the user in its place.
    var hasDevices: Bool { get }
    /// Returns false once the actions of `content` have nothing left to act on, such as a deleted
    /// workspace purged from the trash.
    func canAct(on content: NoticeContent) -> Bool
    /// Plays the sound or posts the banner the center asks for.
    func perform(_ effect: NoticeEffect)
    /// Takes a notice the user answered: closed, acted on, or saw its tab, in the stack or the history.
    func answered(_ notice: UUID)
}

/// The time the center's timers go by; tests move it by hand.
package nonisolated struct NoticeClock: Sendable {
    /// The current instant.
    package var now: @Sendable () -> ContinuousClock.Instant
    /// Suspends until `deadline`; throws on cancellation.
    package var sleep: @Sendable (_ deadline: ContinuousClock.Instant) async throws -> Void

    package init(
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        sleep: @escaping @Sendable (_ deadline: ContinuousClock.Instant) async throws -> Void
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// The real clock.
    package static let continuous = NoticeClock(
        now: { ContinuousClock.now },
        sleep: { deadline in try await Task.sleep(until: deadline, clock: .continuous) }
    )
}

/// Work an action of a notice started that goes on after the click, such as Retry.
package enum NoticeActionWork: Sendable, Hashable {
    /// It goes on: the notice's actions wait for it.
    case running
    /// It went through and told its outcome in a notice of its own: the notice's actions are spent.
    case done
}

/// One notification of Drakkar: in a window's stack, or a row of the history once it left.
package struct Notice: Identifiable, Sendable, Hashable {
    /// Stable for the notice's life, joins included: a macOS banner and a click on it refer to it.
    package let id: UUID
    /// Its switches in Settings; `nil` for a reply to the user's own action, which always shows.
    package var category: NoticeCategory?
    package var source: NoticeSource
    /// What it tells, with the data its actions need.
    package var content: NoticeContent
    /// How many events joined in it: `Tasks added ×5`.
    package var count: Int
    /// When the first event came.
    package var postedAt: ContinuousClock.Instant
    /// When the last event joined; the history shows this time.
    package var updatedAt: ContinuousClock.Instant
    package var lifetime: NoticeLifetime
    /// True when it went without a reaction while it waited for one; the history rings it.
    package var isMissed = false
    /// When it left the stack, or reached the history without being shown; `nil` while in the stack.
    package var leftAt: ContinuousClock.Instant?
    /// Until when Undo and Retry work once it left the stack: two minutes after it left, no longer than
    /// the thing they act on lasts; `nil` while in the stack.
    package var actionsUntil: ContinuousClock.Instant?
    /// True once its Undo went through: the history shows `Undone` instead.
    package var isUndone = false
    /// Work one of its actions started, such as Retry; `nil` before any and after one failed, so it can run
    /// again.
    package var actionWork: NoticeActionWork?
    /// How long the thing its actions act on lasts, such as a deleted task's Undo.
    var domainDeadline: ContinuousClock.Instant?
    /// True while it counts in the bell's number: missed and not yet looked at in the history.
    var countsAsMissed = false

    /// True when leaving without a reaction makes it missed.
    package var awaitsReaction: Bool {
        content.awaitsReaction
    }

    /// True when opening the source tab takes it off the stack.
    ///
    /// Scratch's backlog changes stay: Scratch on screen shows its agent's answer, not the backlog of the project
    /// the agent changed, and it counts as seen again at every change of what the user sees while it floats.
    var goesWhenTabSeen: Bool {
        if source.isScratch, case .backlog = content { return false }
        return content.goesWhenTabSeen
    }

    /// How long Undo and Retry wait for the user once a notice left the stack.
    package static let actionWindow = Duration.seconds(120)
}
