import DrakkarModel
import Foundation
import Observation

/// A machine a workspace can move to, as Move to › lists it.
package struct MoveTarget: Hashable, Sendable {
    package var machine: MachineSummary
    /// The project's folder there, `no drakkar yet`, or why it cannot be picked.
    package var note: String?
    package var isEnabled: Bool

    package init(machine: MachineSummary, note: String? = nil, isEnabled: Bool = true) {
        self.machine = machine
        self.note = note
        self.isEnabled = isEnabled
    }

    /// The project's other machines: an offline one greyed with since when, one without the project's place with
    /// `no <project> yet` (Move clones it first), one whose host is not the window's yet with why.
    package static func targets(
        of project: String,
        from current: String,
        machines: [MachineSummary],
        places: [String: String]
    ) -> [MoveTarget] {
        machines.filter { $0.name != current }.map { machine in
            guard machine.health.takesWorkspaces else {
                return MoveTarget(machine: machine, note: machine.health.word, isEnabled: false)
            }
            return MoveTarget(machine: machine, note: places[machine.name] ?? "no \(project) yet")
        }
    }
}

/// What only the user can solve before a move: Move stays off, the reason in red with its action.
package enum MoveBlocker: Hashable, Sendable {
    /// The target lacks room, sizes as the user reads them.
    case noSpace(free: String, needed: String)
    case offline(since: String)
    /// The agent is not signed in on the target: it could not go on there.
    case signedOut(AgentKind)
    /// The agent is not signed in on this Mac, the target: its sign-in command in a terminal signs it in, then Retry.
    case signedOutHere(AgentKind)
    /// The agent is not on the target server: Install… puts it there.
    case notInstalled(AgentKind)
    /// The agent is not on this Mac, the target: the user installs it, then Retry.
    case notInstalledHere(AgentKind)
    /// What moves uses connections, and the target server does not get them: the user turned its sync off.
    case connectionsOff

    package static func missing(_ agent: AgentKind, on machine: String) -> String {
        "\(agent.productName) isn't installed on \(machine): the agent can't go on there."
    }

    /// The red line of ``connectionsOff`` for the target `machine`.
    package static func connectionsOffText(_ machine: String) -> String {
        "\(machine) doesn't get connections: sync is off."
    }

    /// What Turn on sync of ``connectionsOff`` does besides, under its strip.
    package static func connectionsOffNote(_ machine: String) -> String {
        "All connections go to \(machine)."
    }
}

/// What a workspace takes along, as the source and the target told before the move.
package struct MoveFacts: Hashable, Sendable {
    package var workspace: String
    package var project: String
    package var from: String
    package var to: String
    package var branch: String
    package var commitsNotInOrigin = 0
    /// The branch has an upstream on origin; without one and without commits of its own, it is not pushed yet.
    package var isPushed = true
    package var uncommitted = 0
    package var untracked = 0
    /// Agent tabs that reopen on the target, and sessions without a tab that go to its history.
    package var agentTabs = 0
    package var tabsOfAgent: [AgentKind: Int] = [:]
    package var agent: AgentKind?
    package var agents: [AgentKind] = []
    package var inHistory = 0
    /// The Copy files that go along, secrets and all.
    package var copyFiles: [String] = []
    /// Untracked folders with a repository of their own: they stay on the source.
    package var left: [String] = []
    package var agentsLeft: [AgentKind] = []
    package var leavesSomething: Bool { !left.isEmpty || !agentsLeft.isEmpty }
    package var continuingTabs: Int { agentTabs - agentsLeft.reduce(0) { $0 + (tabsOfAgent[$1] ?? 0) } }
    /// The setup the target runs after the move, `nil` for none.
    package var setup: String?
    /// The agent works: Stop and move stops it first.
    package var agentWorking = false
    /// The target has no place of the project: the move clones it from origin first.
    package var needsPlace = false
    /// The target's agent is older: the move brings it up first.
    package var agentUpdate: VersionChange?
    /// The bytes to send, as the user reads them: `3.5 MB`.
    package var size = ""
    package var blocker: MoveBlocker?

    package init(workspace: String, project: String, from: String, to: String, branch: String) {
        self.workspace = workspace
        self.project = project
        self.from = from
        self.to = to
        self.branch = branch
    }
}

/// A version brought up to another: `2.1.94 → 2.1.96`.
package struct VersionChange: Hashable, Sendable {
    package var agent: AgentKind
    package var from: String
    package var to: String

    package init(agent: AgentKind, from: String, to: String) {
        self.agent = agent
        self.from = from
        self.to = to
    }
}

/// A step of a move, in its order.
package enum MoveStep: Hashable, Sendable {
    case stopAgent, clone, updateAgent, send, importing, verify, switchOver, cleanUp, setup
}

/// What a move asks of the machines: the connection runs it and tells the model where it is.
@MainActor
package protocol WorkspaceMoving: AnyObject {
    /// Starts the move; `stopAgent` stops the working agent first, `runSetup` runs the setup on the target.
    func move(stopAgent: Bool, runSetup: Bool)
    /// Takes the move back; only before Switch.
    func cancel()
    /// Runs the move again from where it stopped.
    func retry()
    /// The blocker's action: a shell on the target for no room, Reconnect, Sign in again….
    func resolve(_ blocker: MoveBlocker)
    /// Add to <machine>… with its other ways than a clone from origin.
    func addOtherWays()
}

/// The Move sheet of a workspace: what moves, then the steps, the failure with what stays, the outcome.
@Observable
@MainActor
package final class MoveWorkspaceModel: MoveSheetModel {
    package enum Stage: Equatable {
        case review
        case moving
        /// Nothing moved: the reason, the output, Retry.
        case failed(MoveStep, reason: String, output: String?)
        case done
        /// The workspace moved, but the source kept its copy: what changed there after the pack is only there.
        case notReleased(String)
    }

    package private(set) var facts: MoveFacts
    package private(set) var stage = Stage.review
    package private(set) var runSetup: Bool
    /// Where each step is, while it moves.
    package private(set) var progress: [MoveStep: InstallItem.Progress] = [:]
    /// The connection dropped at a share of Send: it goes on from there when the target is back.
    package private(set) var lostAt: Int?
    /// The card that shows the sheet, which closing takes down.
    @ObservationIgnored package weak var card: (any MachineCardShown)?
    @ObservationIgnored private let mover: any WorkspaceMoving
    @ObservationIgnored private let closed: () -> Void

    /// - Parameters:
    ///   - facts: What the machines told of the move.
    ///   - mover: What runs the move.
    ///   - closed: Runs once the sheet went: Cancel, Close.
    package init(facts: MoveFacts, mover: any WorkspaceMoving, closed: @escaping () -> Void) {
        self.facts = facts
        self.mover = mover
        self.closed = closed
        runSetup = facts.setup != nil
    }

    /// True while the sheet is up over a window: a move that ends with it closed tells its end in a notice.
    package var isShown: Bool { card != nil }

    /// Takes the sheet down: Cancel, Close, or a move with nothing more to say.
    package func onClose() {
        let shown = card
        card = nil
        shown?.close()
        closed()
    }

    /// The facts measured again: the room freed on the target lifts the blocker by itself.
    package func update(_ facts: MoveFacts) {
        self.facts = facts
    }

    /// The steps the move takes, those only some moves need included when they do.
    package var steps: [MoveStep] {
        var steps: [MoveStep] = []
        if facts.agentWorking { steps.append(.stopAgent) }
        if facts.needsPlace { steps.append(.clone) }
        if facts.agentUpdate != nil { steps.append(.updateAgent) }
        steps += [.send, .importing, .verify, .switchOver, .cleanUp]
        if runSetup, facts.setup != nil { steps.append(.setup) }
        return steps
    }

    // MARK: - What the connection tells

    /// A step began, its share done when it sends bytes: the steps before it are done.
    package func started(_ step: MoveStep, share: Double = 0) {
        lostAt = nil
        progress[step] = .running(share)
        for earlier in steps.prefix(while: { $0 != step }) where progress[earlier] != .done {
            progress[earlier] = .done
        }
    }

    /// A step ended well.
    package func finished(_ step: MoveStep) {
        progress[step] = .done
    }

    /// The connection dropped during Send at `percent`: the move waits for the target.
    package func lost(at percent: Int) {
        lostAt = percent
        progress[.send] = .interrupted("reconnecting…")
    }

    /// A step failed and the move was taken back: why, and what the machine printed.
    package func failed(_ step: MoveStep, reason: String, output: String? = nil) {
        progress[step] = .failed("")
        // The steps it did not reach do not show after the rollback.
        stage = .failed(step, reason: reason, output: output)
    }

    /// The workspace is on the target, its source cleaned up.
    package func moved() {
        for step in steps { progress[step] = .done }
        stage = .done
    }

    /// The setup on the target failed after the move: its step shows it beside the moved workspace's note.
    package func setupFailed() {
        progress[.setup] = .failed("")
    }

    /// The setup on the target did not run after the move: its step shows not reached.
    package func setupNotRun() {
        progress[.setup] = .waiting
    }

    /// The window of the target asks "Run this setup?" first: its step waits for the answer there.
    package func setupWaits() {
        progress[.setup] = .asking
    }

    /// The setup on the target ran after the user's answer there.
    package func setupPassed() {
        progress[.setup] = .done
    }

    /// The workspace is on the target, but the source could not clean up its copy: why.
    package func movedButKept(_ error: String) {
        for step in steps where step != .cleanUp { progress[step] = .done }
        progress[.cleanUp] = .interrupted("kept")
        stage = .notReleased(error)
    }

    // MARK: - The sheet

    /// A button, link or tick of the sheet.
    package func press(_ action: MoveSheetAction) {
        switch action {
        case .confirm:
            start()
        case .cancel:
            cancel()
        case .close:
            onClose()
        case .retry:
            stage = .moving
            progress = progress.filter { $0.value == .done }
            mover.retry()
        case .toggleCheck:
            runSetup.toggle()
        case .blockerLink:
            if let blocker = facts.blocker { mover.resolve(blocker) }
        case .link:
            mover.addOtherWays()
        }
    }

    /// Move, unless only the user can solve what stops it.
    private func start() {
        guard facts.blocker == nil else { return }
        stage = .moving
        progress = [:]
        mover.move(stopAgent: facts.agentWorking, runSetup: runSetup && facts.setup != nil)
    }

    /// Cancel: the move is taken back before Switch; from Switch on the target may take the workspace, and nothing
    /// is.
    private func cancel() {
        guard progress[.switchOver] != .done else { return }
        if stage == .moving {
            guard progress[.switchOver] == nil else { return }
            mover.cancel()
        }
        onClose()
    }

    /// What the sheet shows at the stage the move is at.
    package var sheet: MoveSheet {
        var sheet = MoveSheet(title: "Move \(facts.workspace)", route: "\(facts.from) → \(facts.to)")
        switch stage {
        case .review: review(&sheet)
        case .moving: moving(&sheet)
        case .failed(let step, let reason, let output): failed(&sheet, step: step, reason: reason, output: output)
        case .done: done(&sheet)
        case .notReleased(let error): kept(&sheet, error: error)
        }
        return sheet
    }

    private func review(_ sheet: inout MoveSheet) {
        let to = facts.to
        sheet.heading = "Moves to \(to)"
        if let blocker = facts.blocker { sheet.blocker = Self.strip(of: blocker, to: to) }
        if facts.agentWorking { sheet.lines.append(.init("Stop the agent", icon: .stop, detail: "continues on \(to)")) }
        if facts.needsPlace {
            sheet.lines.append(.init("Clone \(facts.project) to \(to)", icon: .clone, detail: "from origin"))
        }
        sheet.lines.append(.init("Branch \(facts.branch)", icon: .branch, detail: Self.branchDetail(of: facts)))
        if facts.uncommitted + facts.untracked > 0 {
            sheet.lines.append(
                .init(
                    "Uncommitted changes",
                    icon: .changes,
                    detail: "\(facts.uncommitted) · \(facts.untracked) untracked"
                )
            )
        }
        if facts.agentTabs + facts.inHistory > 0 {
            sheet.lines.append(
                .init(
                    "Agent tabs · reopen on \(to)",
                    agent: facts.agent,
                    detail: "\(facts.agentTabs)",
                    extra: facts.inHistory > 0 ? "+\(facts.inHistory) in history" : nil
                )
            )
        }
        sheet.warnings += warnings
        if let setup = facts.setup { sheet.check = ("Run setup on \(to): `\(setup)`", runSetup) }
        let primary: String
        if facts.needsPlace {
            primary = "Add \(facts.project) and move"
            sheet.link = "Other ways to add \(facts.project)…"
        } else {
            primary = facts.agentWorking ? "Stop and move" : "Move to \(to)"
        }
        sheet.hints = [KeyHint("↵", facts.agentWorking ? "stop and move" : "move"), KeyHint("Esc", "cancel")]
        if facts.needsPlace { sheet.hints = [] }
        sheet.buttons = [
            .init(title: "Cancel", kind: .secondary, action: .cancel),
            .init(title: primary, kind: .primary, isEnabled: facts.blocker == nil, action: .confirm),
        ]
    }

    private var warnings: [String] {
        var warnings: [String] = []
        if !facts.copyFiles.isEmpty {
            let files = facts.copyFiles.map { "`\($0)`" }.joined(separator: ", ")
            warnings.append("Copy files \(files) go as they are — with any secrets in them.")
        }
        if !facts.left.isEmpty {
            let folders = facts.left.map { "`\($0)`" }.joined(separator: ", ")
            warnings.append(
                "\(folders) stay\(facts.left.count == 1 ? "s" : "") on \(facts.from): a folder with a repository of "
                    + "its own doesn't move."
            )
        }
        for agent in facts.agentsLeft {
            warnings.append(
                "\(agent.productName) conversations stay on \(facts.from): \(agent.productName) isn't installed there."
            )
        }
        return warnings
    }

    /// `3 commits not in origin`, `in origin`, or `not pushed` for a branch without an upstream.
    private static func branchDetail(of facts: MoveFacts) -> String {
        let commits = facts.commitsNotInOrigin
        if commits > 0 { return plural(commits, "commit") + " not in origin" }
        return facts.isPushed ? "in origin" : "not pushed"
    }

    private static func strip(of blocker: MoveBlocker, to: String) -> MoveSheet.Blocker {
        switch blocker {
        case .noSpace(let free, let needed):
            .init(text: "\(to) has \(free) free; the move needs about \(needed).", link: "Open terminal on \(to)")
        case .offline(let since): .init(text: "\(to) is offline since \(since).", link: "Reconnect")
        case .signedOut(let agent):
            .init(
                text: "\(agent.displayName) isn't signed in on \(to): the agent can't go on there.",
                link: "Sign in again…"
            )
        case .signedOutHere(let agent):
            .init(
                text: "\(agent.displayName) isn't signed in on \(to): the agent can't go on there.",
                link: "Retry",
                command: agent.signInCommand
            )
        case .notInstalled(let agent): .init(text: MoveBlocker.missing(agent, on: to), link: "Install…")
        case .notInstalledHere(let agent): .init(text: MoveBlocker.missing(agent, on: to), link: "Retry")
        case .connectionsOff: .init(text: MoveBlocker.connectionsOffText(to), link: "Turn on sync")
        }
    }

    /// The setup's line: `Setup on dev-1`, or that it waits for the answer to "Run this setup?" there.
    private var setupItem: InstallItem {
        let title = progress[.setup] == .asking ? "Setup waits for your answer on \(facts.to)" : "Setup on \(facts.to)"
        return InstallItem(title, detail: facts.setup ?? "")
    }

    /// The step's line: its title, its detail and where it is.
    private func item(_ step: MoveStep) -> InstallItem {
        let to = facts.to
        var item: InstallItem =
            switch step {
            case .stopAgent: InstallItem("Stop the agent")
            case .clone: InstallItem("Clone \(facts.project) to \(to)", detail: "from origin")
            case .updateAgent:
                InstallItem(
                    "Update \(facts.agentUpdate?.agent.productName ?? "the agent") on \(to)",
                    detail: facts.agentUpdate.map { "\($0.from) → \($0.to)" } ?? ""
                )
            case .send: InstallItem("Send to \(to)", detail: facts.size)
            case .importing: InstallItem("Import on \(to)")
            case .verify: InstallItem("Verify")
            case .switchOver: InstallItem("Switch to \(to)")
            case .cleanUp: InstallItem("Clean up \(facts.from)")
            case .setup: setupItem
            }
        item.progress = progress[step] ?? .waiting
        if step == .send, let lostAt {
            item.title = "Send to \(to) — connection lost at \(lostAt)%"
        }
        return item
    }

    private func moving(_ sheet: inout MoveSheet) {
        sheet.steps = steps.map(item)
        if let lostAt {
            sheet.note =
                "The move continues from \(lostAt)% when \(facts.to) is back. Nothing changed on \(facts.from)."
        }
        let switched = progress[.switchOver] != nil
        sheet.footnote = switched ? nil : "Cancel works until Switch"
        sheet.buttons = [.init(title: "Cancel", kind: .secondary, isEnabled: !switched, action: .cancel)]
    }

    private func failed(_ sheet: inout MoveSheet, step: MoveStep, reason: String, output: String?) {
        // The steps it did not reach do not show: the move was taken back.
        let shown = steps.prefix { $0 != step } + [step]
        sheet.steps = shown.map(item)
        sheet.problem = .init(
            reason: reason,
            output: output,
            after: "Nothing moved: \(facts.workspace) stays on \(facts.from), its tabs reopen here."
        )
        sheet.buttons = [
            .init(title: "Close", kind: .secondary, action: .close),
            .init(title: step == .verify ? "Try again" : "Retry", kind: .primary, action: .retry),
        ]
    }

    private func done(_ sheet: inout MoveSheet) {
        sheet.steps = steps.map(item)
        // While the target's window asks "Run this setup?", the way on is there: the steps alone tell it.
        let asks = progress[.setup] == .asking
        let tabs = facts.continuingTabs
        var note =
            "\(facts.workspace) moved to \(facts.to)."
            + (tabs == 0
                ? ""
                : " \(plural(tabs, "agent tab")) reopened there; each continues its conversation with "
                    + "your next message.")
        if runSetup, let setup = facts.setup, progress[.setup] == .done { note += " Setup ran: \(setup)." }
        sheet.note = asks ? nil : note
        if facts.leavesSomething {
            sheet.warnings = []
            var reasons: [String] = []
            var explanations: [String] = []
            if !facts.left.isEmpty {
                reasons.append("\(facts.left.joined(separator: ", ")) stayed on \(facts.from) with the old folder.")
                explanations.append(
                    "A folder with a repository of its own doesn't move; it's in the Trash of \(facts.from)."
                )
            }
            for agent in facts.agentsLeft {
                reasons.append(MovedWorkspace.conversationsStayed(of: agent, on: facts.from))
            }
            sheet.problem = .init(
                reason: reasons.joined(separator: " "),
                after: explanations.isEmpty ? nil : explanations.joined(separator: " ")
            )
        }
        let close: MoveSheet.Button.Kind = asks ? .secondary : .primary
        sheet.buttons = [.init(title: "Close", kind: close, action: .close)]
    }

    private func kept(_ sheet: inout MoveSheet, error: String) {
        sheet.steps = steps.filter { $0 != .setup || runSetup }.map(item)
        sheet.problem = .init(
            reason: "\(facts.workspace) moved to \(facts.to), but \(facts.from) kept its copy.",
            output: error,
            after: "What changed there after the move started is only on \(facts.from). Drakkar cleans it up when "
                + "nothing changed there."
        )
        sheet.buttons = [.init(title: "Close", kind: .primary, action: .close)]
    }
}
