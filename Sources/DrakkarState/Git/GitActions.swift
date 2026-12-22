import DrakkarModel
import Observation

/// The Git dialogs of a project's window.
@MainActor
package protocol GitDialogs: AnyObject {
    /// True while one of the project's Git dialogs is open.
    var isPresenting: Bool { get }
}

/// The git work of the Git actions of one project window: which runs now, and the last Update project choice.
///
/// Another action waits while one runs. A repository of a folder of several shares its folder's.
@Observable
package final class GitActions {
    /// What came of Push in the Push window.
    package enum PushEnd: Sendable, Hashable {
        /// The push went through: the notice to show.
        case pushed(GitActionReport)
        /// The remote has commits the branch lacks: the window turns into Push rejected.
        case rejected
        /// The push failed, and the window says why.
        case failed
    }

    /// What ⌥⌘T came to before its window.
    package enum UpdateStart: Sendable, Hashable {
        /// It ran without the window: the notice to show, `nil` when it failed and the store's error says why.
        case ran(GitActionReport?)
        /// The window opens: to choose Merge or Rebase, or to say why Update cannot run.
        case asks
    }

    /// The last Update project choice, offered again.
    package var updateMode = UpdateMode.merge
    /// True while a Checkout from a branch row's `›` menu runs.
    package internal(set) var isCheckingOut = false
    /// True while Update all projects runs.
    package internal(set) var isUpdatingAll = false
    /// True while an update runs: Update project's with its window closed, or Push rejected's.
    package internal(set) var isUpdating = false
    /// True while a push runs, its window closed or not.
    package internal(set) var isPushing = false
    /// True while Merge, Rebase or Cherry-pick of a menu runs.
    package internal(set) var isIntegrating = false
    /// The model of the Commit window last opened: its running commit keeps it after the window goes.
    package weak var commit: CommitStore?
    /// Tells whether one of the project's Git dialogs is open.
    @ObservationIgnored package weak var dialogs: (any GitDialogs)?
    /// The running push and its activity, which shows in the corner of the status bar once its window closes.
    @ObservationIgnored private var pushing: (store: PushStore, activity: ActivityHandle?)?

    package init() {}

    /// True while a commit, or a conflict's resolution in the Commit window, runs: its window closed or not.
    package var isCommitting: Bool { commit?.phase == .committing }

    /// True while a Git dialog is open, an update, a push, a commit, a checkout, a merge or a rebase runs: another
    /// Git action would race it for the branch and git's index lock.
    package var isBusy: Bool {
        dialogs?.isPresenting == true || isUpdating || isUpdatingAll || isPushing || isCommitting || isCheckingOut
            || isIntegrating
    }

    // MARK: - Push

    /// Pushes what the Push window `store` shows, in the corner of the status bar once its window closes; another
    /// push of the project waits for it.
    ///
    /// - Returns: How it ended; `nil` when it did not start, as while another push runs.
    package func push(_ store: PushStore) async -> PushEnd? {
        guard store.canPush, !isPushing else { return nil }
        isPushing = true
        let activity = Self.begin(
            "Pushing \(store.branch ?? "HEAD")",
            of: store.project,
            detail: store.target.map { "to \($0)" } ?? "",
            isShownElsewhere: true
        )
        pushing = (store, activity)
        let report = await store.push()
        // Off before the window closes: its end opens the next project's Push, which a running push refuses.
        isPushing = false
        activity?.end()
        pushing = nil
        if let report { return .pushed(report) }
        return store.phase == .rejected ? .rejected : .failed
    }

    /// Shows the running push of the Push window `store` in the corner of the status bar, as its window closed.
    package func pushWindowClosed(_ store: PushStore) {
        guard let pushing, pushing.store === store else { return }
        pushing.activity?.update { $0.isShownElsewhere = false }
    }

    /// Brings the remote's commits into the branch of Push rejected `store`, then pushes when `andPush` is set;
    /// other Git actions wait for it, its window closed or not.
    ///
    /// - Returns: The notice to show, `nil` when it failed and the window says why. Its choice of Merge or Rebase
    ///   is kept for the next Update.
    package func update(rejected store: PushStore, andPush: Bool) async -> GitActionReport? {
        isUpdating = true
        let report = await store.update(andPush: andPush)
        isUpdating = false
        guard let report else { return nil }
        updateMode = store.updateMode
        return report
    }

    // MARK: - Update project

    /// Update project ⌥⌘T up to its window: fetches, then moves a branch with no commits of its own to its upstream
    /// at once, in the corner of the status bar.
    ///
    /// Another update waits from the start, the fetch included.
    package func start(_ update: UpdateStore) async -> UpdateStart {
        isUpdating = true
        let activity = update.project.flatMap { Self.begin("Updating \($0.mainName)", of: $0, detail: "fetching") }
        switch await update.start() {
        case .failed:
            activity?.end()
            isUpdating = false
            return .ran(nil)
        case .fastForward:
            activity?.update { $0.detail = update.upstream.map { "fast-forwarding to \($0)" } ?? "" }
            let outcome = await update.fastForward()
            activity?.end()
            switch outcome {
            case .updated(let report):
                isUpdating = false
                return .ran(report)
            case .failed:
                isUpdating = false
                return .ran(nil)
            case .diverged:
                // Commits of the branch's own came meanwhile: Merge or Rebase is the user's to choose.
                isUpdating = false
                return .asks
            }
        case .diverged, .cannotUpdate:
            activity?.end()
            isUpdating = false
            return .asks
        }
    }

    /// Update in the window of Update project `update`: keeps its choice, then runs it in the corner of the status
    /// bar with the window closed.
    ///
    /// Another update waits from the call on, before the work starts.
    /// - Parameters:
    ///   - update: The window's model.
    ///   - then: Runs with the notice to show once the update ended, `nil` when it failed and the store's error
    ///     says why.
    /// - Returns: The work; `nil` when it did not start, as while another update runs.
    @discardableResult
    package func run(
        _ update: UpdateStore,
        then: @escaping (GitActionReport?) async -> Void
    ) -> Task<Void, Never>? {
        guard update.canUpdate, !isUpdating else { return nil }
        updateMode = update.mode
        isUpdating = true
        return Task {
            let activity = Self.begin(
                "Updating \(update.branch ?? "HEAD")",
                of: update.project,
                detail: update.upstream.map { update.mode == .merge ? "merging \($0)" : "rebasing onto \($0)" } ?? ""
            )
            let report = await update.update()
            activity?.end()
            isUpdating = false
            await then(report)
        }
    }

    /// Update all projects of the folder of several `root`: Update project in each repository, in the corner of
    /// the status bar.
    ///
    /// - Parameters:
    ///   - root: The folder.
    ///   - details: Upstream and range reads.
    ///   - choose: Asks Merge or Rebase for the projects whose branch has diverged; the answer is kept as the last
    ///     Update choice.
    /// - Returns: What happened in each project; `nil` when it did not start, as while other git work runs.
    package func updateAllProjects(
        of root: ProjectStore,
        details: any GitDetails,
        choose: (_ diverged: [String]) async -> UpdateMode?
    ) async -> ProjectsReport? {
        guard root.repository.isMultiRepo, !isBusy else { return nil }
        isUpdatingAll = true
        let repositories = root.rootRepositories
        let activity = Self.begin(
            "Updating \(plural(repositories.count, "project"))",
            of: root,
            detail: repositories.map(\.project.name).joined(separator: ", ")
        )
        let report = await ProjectsUpdate.run(repositories, details: details) { diverged in
            let mode = await choose(diverged)
            if let mode { updateMode = mode }
            return mode
        }
        // Off before the notice: an action picked as soon as it shows would be refused while the log reloads.
        isUpdatingAll = false
        activity?.end()
        return report
    }

    // MARK: - Branch actions

    /// Checks out `ref` in the main checkout of `project`, from a branch row's `›` menu.
    ///
    /// A second Checkout while one runs, or one while other git work runs, does not start: two at once would race
    /// for git's index lock.
    /// - Returns: The notice to show; `nil` when it did not start.
    /// - Throws: Why git refused.
    package func checkOut(_ ref: BranchRef, in project: ProjectStore, details: any GitDetails) async throws
        -> GitActionReport?
    {
        guard !isBusy else { return nil }
        isCheckingOut = true
        // Off before the notice: an action picked as soon as it shows would be refused while the log reloads.
        defer { isCheckingOut = false }
        return try await CheckoutStore.checkout(ref, in: project, details: details)
    }

    /// Merge or Rebase of a branch's menu, in the corner of the status bar.
    ///
    /// Other git work waits from the call on, before the work starts.
    /// - Parameters:
    ///   - mode: Merge `branch` into the main checkout's branch, or rebase that branch onto it.
    ///   - branch: The branch, as its menu names it.
    ///   - project: Its repository.
    ///   - details: Counts the files a merge brought.
    ///   - then: Runs with what to tell once git is done.
    /// - Returns: The work; `nil` when it did not start, as while a merge or rebase waits in the main checkout.
    @discardableResult
    package func integrate(
        _ mode: PullMode,
        _ branch: String,
        in project: ProjectStore,
        details: any GitDetails,
        then: @escaping (BranchIntegration.Outcome) async -> Void
    ) -> Task<Void, Never>? {
        let current = project.main.branch ?? "HEAD"
        return run(
            mode == .merge ? "Merging \(branch) into \(current)" : "Rebasing \(current) onto \(branch)",
            detail: "",
            in: project,
            work: { await BranchIntegration.run(mode, branch, in: project, details: details) },
            then: then
        )
    }

    /// Cherry-pick of a commit's menu in the Git log, in the corner of the status bar, as ``integrate(_:_:in:details:then:)``.
    ///
    /// - Parameters:
    ///   - commit: The full hash.
    ///   - project: The commit's repository, whose main checkout changes.
    ///   - details: Counts the files the new commit changes.
    ///   - then: Runs with what to tell once git is done.
    /// - Returns: The work; `nil` when it did not start.
    @discardableResult
    package func cherryPick(
        _ commit: String,
        in project: ProjectStore,
        details: any GitDetails,
        then: @escaping (BranchIntegration.Outcome) async -> Void
    ) -> Task<Void, Never>? {
        run(
            "Cherry-picking \(GitText.short(commit))",
            detail: "onto \(project.main.branch ?? "HEAD")",
            in: project,
            work: { await CommitCherryPick.run(commit, in: project, details: details) },
            then: then
        )
    }

    private func run(
        _ title: String,
        detail: String,
        in project: ProjectStore,
        work: @escaping () async -> BranchIntegration.Outcome,
        then: @escaping (BranchIntegration.Outcome) async -> Void
    ) -> Task<Void, Never>? {
        guard !isBusy, project.gitState.inProgress == nil else { return nil }
        isIntegrating = true
        let activity = Self.begin(title, of: project, detail: detail)
        return Task {
            let outcome = await work()
            // Git is done: the next action need not wait for the log to be read again.
            isIntegrating = false
            activity?.end()
            await then(outcome)
        }
    }

    /// Shows git's work for `project` in the corner of the status bar while it runs.
    ///
    /// - Parameters:
    ///   - title: `Pushing main`.
    ///   - project: The project the work is on.
    ///   - detail: The activity's detail line.
    ///   - isShownElsewhere: True while a window of its own shows it, such as Push.
    /// - Returns: The activity; `nil` once the project is closed.
    private static func begin(
        _ title: String,
        of project: (any GitActivityProject)?,
        detail: String,
        isShownElsewhere: Bool = false
    ) -> ActivityHandle? {
        guard let project, let app = project.windowApp?.activitiesApp, let machine = project.activityMachine else {
            return nil
        }
        return app.activities.begin(
            title,
            on: machine,
            place: project.project.name,
            detail: detail,
            by: .user,
            afterQuit: .startsOver,
            isShownElsewhere: isShownElsewhere
        )
    }
}

/// Push… ⇧⌘K of a folder of several: the projects with commits to push, whose Push windows open one after
/// another.
package struct PushQueue {
    private var waiting: ArraySlice<ProjectStore>

    /// Queues those of `projects` ahead of their upstream, in their order.
    package init(_ projects: [ProjectStore]) {
        waiting = projects.filter { $0.gitState.ahead > 0 }[...]
    }

    /// True when no project has commits to push.
    package var isEmpty: Bool { waiting.isEmpty }

    /// Takes the project whose Push opens next; `nil` once every one had its turn.
    package mutating func next() -> ProjectStore? {
        waiting.popFirst()
    }
}
