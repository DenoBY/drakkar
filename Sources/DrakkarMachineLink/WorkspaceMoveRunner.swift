import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation
import Observation

/// Runs the Move of one workspace for its sheet: stops its agent and closes its tabs, clones the project to the
/// machine first when it has no place there, moves the workspace with ``WorkspaceMove``, opens the tabs on the
/// machine it went to, and runs the setup there when the sheet asked.
///
/// A move that did not happen opens the tabs again where the workspace stayed.
@MainActor
final class WorkspaceMoveRunner: WorkspaceMoving {
    /// The two machines of a move and what the window knows of them.
    ///
    /// It holds the project's stores weakly: a move that waits for Retry outlives a project closed meanwhile, and ends
    /// at its next step, its journals left to the machines' cleanup.
    struct Route {
        /// The store of the project's tab, whose places the move goes between.
        weak var tab: ProjectStore?
        /// The store that lists the workspace now.
        weak var source: ProjectStore?
        var workspace: WorkspaceModel
        /// The project, named while its stores may be gone.
        var project: Project
        /// The host of the machine the workspace leaves.
        var sourceClient: HostClient
        /// The machines as the user names them.
        var from: String
        var to: String
        /// The machine the workspace goes to, and its host.
        var target: HostID
        var targetClient: HostClient
        /// True when the machine it goes to is a server: the move checks its host's agent, else the one this Mac's agents
        /// start.
        var targetIsServer: Bool
        var sourceIsServer: Bool
    }

    weak var model: MoveWorkspaceModel?
    private let route: Route
    private weak var places: PlaceSheets?
    /// The move's id: Retry goes on with the same one, where both journals are.
    let id = UUID()
    private var relay: MoveSheetRelay?
    private var run: Task<Void, Never>?
    /// The tabs closed for the move, until they open again on one of the machines.
    private var closed: [MovedTab]?
    private var runsSetup = false
    private var cancelled = false
    /// The workspace is on the target: nothing of the move is taken back any more.
    private var hasArrived = false
    /// A machine stayed away: both journals keep the move for Retry, with the same id.
    private var waitsForMachine = false
    /// The move reached Switch: from then on the target may hold the workspace, and Cancel takes nothing back.
    private var switching = false
    /// Cancel under way: once the run ended, it goes on with the move, leaves it for Retry or takes it back.
    private var cancelling: Task<Void, Never>?
    /// The look at the target's sign-in under way.
    private var signInCheck: Task<Void, Never>?
    /// Told once the move ended, however it did.
    private let ended: () -> Void
    /// The move under way as the corner of the status bar shows it.
    private var activity: ActivityHandle?

    private static let log = DrakkarLog(.machines)
    /// How long a move retries the first step while the agent it stopped is still on its way out.
    private static let agentExitWait: Duration = .seconds(10)
    /// How long the project's new place takes to show in the window after the clone.
    private static let placeWait: Duration = .seconds(30)

    /// - Parameters:
    ///   - route: What moves where.
    ///   - places: The sheets of the places, which keep the move while it runs.
    ///   - ended: Told once the move ended, however it did.
    init(route: Route, places: PlaceSheets?, ended: @escaping () -> Void) {
        self.route = route
        self.places = places
        self.ended = ended
    }

    /// True from Move until the move ended or was taken back, and while it waits for a machine for Retry.
    ///
    /// The sheet may close meanwhile, and the workspace's row opens it again. A move whose project closed while it
    /// waited is the machines' cleanup's.
    var holdsMove: Bool { run != nil || cancelling != nil || (waitsForMachine && route.tab != nil) }

    // MARK: - WorkspaceMoving

    func move(stopAgent: Bool, runSetup: Bool) {
        runsSetup = runSetup
        start(stopAgent: stopAgent)
    }

    func retry() {
        start(stopAgent: route.source?.agentWorks(in: route.workspace) ?? false)
    }

    func cancel() {
        guard let run, !switching, cancelling == nil else { return }
        cancelled = true
        run.cancel()
        let move = makeMove()
        let id = id
        let target = route.targetClient
        cancelling = Task { [weak self] in
            await run.value
            guard let self else { return }
            defer { cancelling = nil }
            // Re-check after await: the move may have reached the target before Cancel did.
            guard !hasArrived else { return }
            let took: Bool?
            if relay == nil {
                // The move never ran: the target has nothing of it.
                took = false
            } else {
                took = await Self.targetTook(id, on: target)
            }
            // Re-check after await: a Retry may have started the move again.
            guard self.run == nil, !hasArrived else { return }
            await endCancelled(took: took, move: move)
        }
    }

    /// Ends the cancelled move by whether the target took the workspace: it goes on, waits for Retry or is taken back.
    private func endCancelled(took: Bool?, move: WorkspaceMove) async {
        switch took {
        case true?:
            // The target took the workspace: the move goes on to its end instead.
            cancelled = false
            start(stopAgent: false)
        case nil:
            // Taking the move back now could leave the workspace on both machines: it waits for Retry.
            if Self.givesBackTabs(targetTook: nil, switching: switching) { giveBackTabs() }
            relay?.failed(.interrupted)
            waitForMachine()
        case false?:
            if await move.abort(id) {
                giveBackTabs()
                finish()
            } else if run == nil, !hasArrived {
                // Re-check after await: the target took the workspace meanwhile, and the move goes on to its end.
                cancelled = false
                start(stopAgent: false)
            }
        }
    }

    func resolve(_ blocker: MoveBlocker) {
        guard let machines = places?.machines else { return }
        switch blocker {
        case .offline: machines.model.perform(.reconnect(route.to))
        case .signedOut(let agent): machines.model.perform(.signIn(route.to, agent))
        case .signedOutHere: startSignInCheck()
        case .notInstalled(let agent): machines.model.perform(.installAgent(route.to, agent))
        case .notInstalledHere: startSignInCheck()
        case .noSpace:
            openTerminalOnTarget()
        // A workspace's move does not look at connections: its agents start without them as anywhere else.
        case .connectionsOff: break
        }
    }

    func addOtherWays() {
        model?.onClose()
        places?.addTo(projectAt: route.project.root, on: route.to)
    }

    // MARK: - Before the move

    /// The agent of the workspace's tabs, which the move stops and goes on with on the target; without one open, the
    /// agent it ran last.
    private var movedAgent: AgentKind {
        closed?.lazy.map(\.kind).first(where: \.isAgent) ?? route.source?.agent(of: route.workspace)
            ?? Settings().mainAgent(for: .servers)
    }

    /// Empty until the sheet read them: a workspace of shells needs none on the target.
    private var movedAgents: [AgentKind] { model?.facts.agents ?? [] }

    /// Starts the look at the target's sign-in again, in place of the one under way.
    func startSignInCheck() {
        signInCheck?.cancel()
        signInCheck = Task { [weak self] in await self?.checkSignIn() }
    }

    /// Asks whether the agents that move are on the target and signed in there, and tells the sheet.
    ///
    /// An agent moved where it is not could not go on. While one is not, it asks again until the sheet goes or the move
    /// starts.
    private func checkSignIn() async {
        let agents = movedAgents.compactMap { kind in targetAgent(kind).map { (kind: kind, agent: $0) } }
        guard !agents.isEmpty else { return }
        while let model, model.stage == .review, places?.moves[route.workspace.path]?.runner === self,
            !Task.isCancelled
        {
            var blocker: MoveBlocker?
            do {
                for (kind, agent) in agents where blocker == nil {
                    blocker = try await self.blocker(of: agent, kind)
                }
            } catch {
                // The move checks the sign-in itself; the sheet goes without the blocker.
                Self.log.error("A move's sign-in check failed", error: error)
                return
            }
            // Re-check after await: the move may have started, the sheet gone, or a Retry asked again.
            guard let model = self.model, model.stage == .review, !Task.isCancelled else { return }
            var facts = model.facts
            if let blocker {
                facts.blocker = blocker
            } else if facts.blocker.map(Self.isOfAgent) == true {
                facts.blocker = nil
            }
            if facts != model.facts { model.update(facts) }
            guard blocker != nil else { return }
            try? await Task.sleep(for: PlaceSheets.roomRecheck)
        }
    }

    private func blocker(of agent: any MoveAgent, _ kind: AgentKind) async throws(HostError) -> MoveBlocker? {
        if try await agent.version() == nil {
            return route.targetIsServer ? .notInstalled(kind) : .notInstalledHere(kind)
        }
        if try await agent.isSignedIn() { return nil }
        return route.targetIsServer ? .signedOut(kind) : .signedOutHere(kind)
    }

    /// True for the blockers of an agent, which only ``checkSignIn()`` sets and lifts.
    private static func isOfAgent(_ blocker: MoveBlocker) -> Bool {
        switch blocker {
        case .signedOut, .signedOutHere, .notInstalled, .notInstalledHere: true
        case .noSpace, .offline, .connectionsOff: false
        }
    }

    /// Reads what the move would carry from the source and the room the target has, and tells the sheet: the folders
    /// that would stay behind, and no room as the blocker; while it lacks room, it reads the target's again until
    /// the sheet goes or the move starts.
    func checkRoom() async {
        guard let copy = route.source?.settings.snapshot().copy else { return }
        let source = HostWorkspaceMove(client: route.sourceClient)
        let estimate: MoveEstimate
        do {
            estimate = try await source.estimate(workspace: route.workspace.path, copy: copy)
        } catch {
            // The move checks the room itself once it packed; the sheet goes without the line.
            Self.log.error("A move's estimate failed", error: error)
            return
        }
        if let model, places?.moves[route.workspace.path]?.runner === self {
            var facts = model.facts
            facts.left = estimate.left
            facts.agentsLeft = estimate.agentsLeft ?? []
            model.update(facts)
        }
        let needed = WorkspaceMove.room(for: estimate)
        while let model, model.stage == .review, places?.moves[route.workspace.path]?.runner === self {
            let free = await freeRoomOnTarget()
            // Re-check after await: the move may have started, or the sheet gone.
            guard let model = self.model, model.stage == .review else { return }
            var facts = model.facts
            let lacks = free.map { $0 < needed } ?? false
            // A sign-in the target lacks stays the blocker: it goes first.
            if lacks, let free, facts.blocker.map(Self.isOfAgent) != true {
                facts.blocker = .noSpace(free: Self.size(free), needed: Self.size(needed))
            } else if case .noSpace? = facts.blocker {
                facts.blocker = nil
            }
            model.update(facts)
            guard lacks else { return }
            try? await Task.sleep(for: PlaceSheets.roomRecheck)
        }
    }

    /// The bytes free where the workspace would go on the target, `nil` when it does not tell.
    private func freeRoomOnTarget() async -> Int64? {
        let folder =
            route.tab?.placeStore(on: route.target)?.project.root.path(percentEncoded: false)
            ?? "~/projects/\(route.project.root.lastPathComponent)"
        return try? await HostPlaces(client: route.targetClient).info(folder).freeBytes
    }

    /// Open terminal on <machine> of no room: the sheet goes, and a shell opens on the target, in the project's main
    /// checkout there when it has one (``PlaceSheets/openShell(on:project:)``); the sheet stays when nothing opened.
    private func openTerminalOnTarget() {
        guard places?.openShell(on: route.to, project: route.project.root) == true else {
            Self.log.notice("Open terminal on the target of a move: nothing opened")
            return
        }
        model?.onClose()
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - The move

    private func start(stopAgent: Bool) {
        guard run == nil else { return }
        cancelled = false
        waitsForMachine = false
        switching = false
        let activity = beginActivity()
        self.activity = activity
        run = Task { [weak self] in
            defer { activity?.end() }
            await self?.perform(stopAgent: stopAgent)
            self?.run = nil
        }
        mark(share: nil)
    }

    /// Shows the move in the corner of the status bar while it runs: Cancel there takes it back until Switch, and a
    /// click on its row opens the sheet again.
    private func beginActivity() -> ActivityHandle? {
        let workspace = route.workspace.name
        let to = route.to
        let stop = { [weak self] in
            guard let self else { return }
            if let model { model.press(.cancel) } else { cancel() }
        }
        return places?.app?.activities.begin(
            "Moving \(workspace) to \(to)",
            on: route.targetIsServer ? .server(to) : .thisMac,
            place: route.project.name,
            by: .user,
            afterQuit: .resumesOnRetry,
            cancel: ActivityCancel(
                title: "Move of \(workspace) cancelled",
                detail: "\(workspace) stays on \(route.from).",
                run: stop
            ),
            reopen: { [weak self] in
                guard let self, let model, !model.isShown else { return }
                _ = places?.machines?.kit.show(.move(model))
            }
        )
    }

    /// The words of a step of the move, as the corner's row tells it.
    private static func detail(of progress: MoveProgress) -> String {
        switch progress {
        case .checking: "checking"
        case .updatingAgent(let agent, _): "updating \(agent.productName)"
        case .packing: "packing"
        case .sending: "sending"
        case .verifying: "verifying"
        case .switching: "switching"
        case .cleaningUp: "cleaning up"
        }
    }

    private func perform(stopAgent: Bool) async {
        guard closeTabs(stopAgent: stopAgent) else {
            projectClosed()
            return
        }
        guard let target = await targetPlace(), !cancelled, let model else { return }
        // An update of the target's agent shows the version it starts from.
        var versions: [AgentKind: String] = [:]
        for agent in movedAgents { versions[agent] = try? await targetAgent(agent)?.version()?.description }
        relay = MoveSheetRelay(
            model: model,
            from: route.from,
            to: route.to,
            targetVersions: versions
        )
        guard let plan = plan(to: target) else { return }
        let outcome = await moveWaitingForAgent(plan)
        // The workspace on the target is the move's outcome even when Cancel came meanwhile: it is not taken back.
        switch outcome {
        case .success(let result):
            let setup = await arrived(result, in: target)
            relay?.moved()
            show(setup)
            tellMoved(setup, to: target, at: result.arrival.workspace.path)
            finish()
        case .failure(.notReleased(let result, let error)):
            let setup = await arrived(result, in: target)
            relay?.failed(.notReleased(result, error))
            show(setup)
            finish()
        case .failure(.interrupted):
            await interrupted()
        case .failure(let failure):
            guard !cancelled else { return }
            giveBackTabs()
            relay?.failed(failure)
            finish()
        }
    }

    /// Closes the workspace's tabs for the move, the first time it runs.
    ///
    /// - Returns: False when its project closed.
    private func closeTabs(stopAgent: Bool) -> Bool {
        guard closed == nil else { return true }
        guard let source = route.source else { return false }
        if stopAgent { model?.started(.stopAgent) }
        closed = source.closeTabsForMove(of: route.workspace)
        if stopAgent { model?.finished(.stopAgent) }
        return true
    }

    /// What moves to the place of `target`; `nil` when the move ended: its project closed, or the place is not read.
    private func plan(to target: ProjectStore) -> MovePlan? {
        guard let copy = route.source?.settings.snapshot().copy else {
            projectClosed()
            return nil
        }
        guard let layout = target.workspaceLayout else {
            fail(.send, reason: "\(route.to) has not read \(route.project.name) yet: Retry once it shows there.")
            return nil
        }
        return MovePlan(
            id: id,
            workspace: route.workspace.path,
            copy: copy,
            project: target.project.root,
            layout: layout,
            from: route.from,
            to: route.to
        )
    }

    /// A machine stayed away past the move's wait: both journals keep the move for Retry.
    private func interrupted() async {
        guard !cancelled else { return }
        let took = await Self.targetTook(id, on: route.targetClient)
        // Re-check after await: a Cancel that came meanwhile decides for itself.
        guard !cancelled else { return }
        // A move cut off from Switch on may have left the workspace on the target: its tabs open there on Retry.
        if Self.givesBackTabs(targetTook: took, switching: switching) { giveBackTabs() }
        relay?.failed(.interrupted)
        waitForMachine()
    }

    /// Whether the target took the workspace of the move `id`, as its journal says; `nil` when it did not tell.
    static func targetTook(_ id: UUID, on target: HostClient) async -> Bool? {
        do {
            guard let status = try await HostWorkspaceMove(client: target).status(id) else { return false }
            return status.step >= .committed
        } catch {
            Self.log.error("A move's target did not tell where the move is", error: error)
            return nil
        }
    }

    /// Whether the tabs a move closed open again where the workspace stayed, once it stopped short: not when the target
    /// took it, nor when the target did not tell and the move had reached Switch.
    static func givesBackTabs(targetTook: Bool?, switching: Bool) -> Bool {
        !(targetTook ?? switching)
    }

    /// Leaves the move in both journals: Retry goes on from where it stopped, its row says it waits.
    private func waitForMachine() {
        waitsForMachine = true
        places?.machines?.marks.moves[route.workspace.path.path] = MoveMark(target: route.to, isWaiting: true)
    }

    /// The store of the project's place on the target, cloned there first when it has none; `nil` when the move ended.
    private func targetPlace() async -> ProjectStore? {
        guard let tab = route.tab else {
            projectClosed()
            return nil
        }
        if let store = tab.placeStore(on: route.target) { return store }
        model?.started(.clone)
        let project = route.project
        guard let app = places?.app, let origin = await app.knownProjects.origin(ofProjectAt: project.root) else {
            fail(.clone, reason: "\(project.name) has no origin to clone from.")
            return nil
        }
        let path = "~/projects/\(project.root.lastPathComponent)"
        do throws(HostError) {
            let place = try await HostPlaces(client: route.targetClient).clone(
                app.knownProjects.projectId(ofProjectAt: project.root),
                origin: origin,
                at: path
            ) { _, _ in }
            app.knownProjects.addPlace(ProjectPlace(hostId: route.target, path: place.path), toProjectAt: project.root)
        } catch {
            fail(.clone, reason: "\(route.to) couldn't clone \(project.name).", output: ErrorText.of(error))
            return nil
        }
        let clock = ContinuousClock()
        let deadline = clock.now + Self.placeWait
        while clock.now < deadline, !cancelled {
            if let store = route.tab?.placeStore(on: route.target), store.workspaceLayout != nil {
                model?.finished(.clone)
                return store
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        fail(.clone, reason: "\(project.name) is on \(route.to), but the window has not read it yet: Retry.")
        return nil
    }

    /// Runs the move; while the agent stopped for it is still on its way out, its session is in use, and the move
    /// asks again.
    private func moveWaitingForAgent(_ plan: MovePlan) async -> Result<MoveResult, MoveFailure> {
        let move = makeMove()
        let clock = ContinuousClock()
        let deadline = clock.now + Self.agentExitWait
        while true {
            do throws(MoveFailure) {
                let result = try await move.run(plan) { [weak self] progress in
                    Task { @MainActor in self?.report(progress) }
                }
                return .success(result)
            } catch {
                guard case .source(.move(.sessionRunning)) = error, clock.now < deadline, !cancelled else {
                    return .failure(error)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func makeMove() -> WorkspaceMove {
        WorkspaceMove(
            source: route.sourceClient,
            target: route.targetClient,
            agents: AgentKind.agents.reduce(into: [:]) { pairs, kind in
                pairs[kind] = targetAgent(kind).map { MoveAgentPair(source: sourceAgent(kind), target: $0) }
            }
        )
    }

    /// The agent of the machine the workspace leaves: a server's host's, or this Mac's agents'.
    private func sourceAgent(_ kind: AgentKind) -> (any MoveAgent)? {
        guard route.sourceIsServer else { return places?.app?.serverPlaces.thisMacMoveAgent(kind) }
        return HostAgentSetupClient(client: route.sourceClient, kind: kind)
    }

    /// The agent of the machine it goes to, which the move brings up to the source's version.
    private func targetAgent(_ kind: AgentKind) -> (any MoveAgent)? {
        route.targetIsServer
            ? HostAgentSetupClient(client: route.targetClient, kind: kind)
            : places?.app?.serverPlaces.thisMacMoveAgent(kind)
    }

    private func report(_ progress: MoveProgress) {
        if case .switching = progress { switching = true }
        guard !cancelled else { return }
        relay?.report(progress)
        var share: Double?
        if case .sending(.workspace, let sent, let total) = progress {
            share = total > 0 ? Double(sent) / Double(total) : 1
            mark(share: share)
        }
        activity?.update { activity in
            activity.detail = Self.detail(of: progress)
            activity.progress = share.map(ActivityProgress.share)
            // From Switch on the workspace is on the target: nothing is taken back any more.
            if case .switching = progress { activity.cancel = nil }
        }
    }

    /// Opens the tabs on the machine the workspace went to, then runs its setup there when the sheet asked.
    ///
    /// - Returns: How the setup ended; `nil` when the sheet asked for none.
    private func arrived(_ result: MoveResult, in target: ProjectStore) async -> MovedSetup? {
        hasArrived = true
        let path = result.arrival.workspace.path
        let moved = closed ?? []
        let agent = movedAgent
        closed = nil
        if await target.waitForWorkspace(at: path) == nil {
            // Its tabs still open there: the folder is the target's, and the list catches up with it.
            Self.log.error("A moved workspace did not show on its machine in time")
        }
        if let tab = route.tab, tab.shownStore === route.source { tab.showPlace(target) }
        let left = Set(model?.facts.agentsLeft ?? [])
        target.reopenMovedTabs(moved, at: path, withoutSessionsOf: left)
        // Its Backlog tasks follow it; the agent that asked for it hears from it by its id, which the move kept.
        route.tab?.noteWorkspaceMoved(
            from: route.workspace.path,
            to: path,
            branch: route.workspace.branch,
            placeRoot: target.project.root
        )
        guard runsSetup, let setup = model?.facts.setup else { return nil }
        model?.started(.setup)
        // The workspace moved whatever the setup does: its strip in the window tells the rest, as for any setup.
        let ran = await target.runMovedSetup(at: path, shown: setup, agent: agent)
        if ran == .waits { follow(setupAt: path, in: target) }
        return ran
    }

    /// Tells the move's end in a notice, unless the sheet is up and still says something.
    ///
    /// A sheet still says a setup that waits for its answer, did not run or failed there, and folders left behind; a
    /// sheet with nothing more to say goes.
    ///
    /// - Parameters:
    ///   - setup: How the setup on the target ended; `nil` when none ran.
    ///   - target: The store of the project's place the workspace went to.
    ///   - path: The workspace's folder there.
    private func tellMoved(_ setup: MovedSetup?, to target: ProjectStore, at path: URL) {
        guard let model, let app = places?.app else { return }
        if model.isShown {
            let ranThrough = setup == nil || setup == .passed
            guard ranThrough, !model.facts.leavesSomething else { return }
            model.onClose()
        }
        let moved = MovedWorkspace(
            workspace: model.facts.workspace,
            machine: route.to,
            agentTabs: model.facts.continuingTabs,
            setup: setup == .passed ? model.facts.setup : nil,
            from: route.from,
            agentsLeft: model.facts.agentsLeft
        )
        // The target's path as its host spells it: this Mac's disk is not asked.
        let tab = target.tabs.first { PathKey.lexical($0.workspacePath) == PathKey.lexical(path) }
        app.appNotices.post(.moved(moved), showing: tab, of: target)
    }

    /// Shows over the moved workspace's steps how its setup ended.
    private func show(_ setup: MovedSetup?) {
        switch setup {
        case .failed?: model?.setupFailed()
        case .notRun?: model?.setupNotRun()
        case .waits?: model?.setupWaits()
        case .passed?, nil: break
        }
    }

    /// Ticks the setup's step once "Run this setup?" of the workspace at `path` was answered in the window, while the
    /// sheet is up: the move is over, so the runner may be gone by then.
    ///
    /// It holds neither the sheet nor the target's store while it waits, and ends once either is gone or the target's
    /// place leaves the window: a sheet closed meanwhile ends it at the target's next change.
    private func follow(setupAt path: URL, in target: ProjectStore) {
        Task { @MainActor [weak model = self.model, weak target, weak app = places?.app] in
            while model != nil, let state = Self.setupState(at: path, in: target, of: app) {
                if let answered = state {
                    switch answered {
                    case .passed: model?.setupPassed()
                    case .failed: model?.setupFailed()
                    case .notRun, .waits: model?.setupNotRun()
                    }
                    return
                }
                await withCheckedContinuation { (changed: CheckedContinuation<Void, Never>) in
                    withObservationTracking {
                        _ = Self.setupState(at: path, in: target, of: app)
                    } onChange: {
                        changed.resume()
                    }
                }
            }
        }
    }

    /// How the setup of the workspace at `path` went, `.some(nil)` while it waits or runs; `nil` once `target` is gone
    /// or no longer shown, as its answer would never come.
    private static func setupState(at path: URL, in target: ProjectStore?, of app: AppStore?) -> MovedSetup?? {
        guard let target, let app,
            app.placeStores.contains(where: { $0 === target })
                || app.appWindows.projects.contains(where: { $0 === target })
        else { return nil }
        return .some(target.answeredSetup(at: path))
    }

    /// Opens the tabs the move closed where the workspace stayed.
    private func giveBackTabs() {
        guard let moved = closed else { return }
        closed = nil
        route.source?.reopenMovedTabs(moved, at: route.workspace.path)
    }

    /// Ends the move whose project closed: what it closed went with the project, and the machines' cleanup takes its
    /// journals over by what they say.
    private func projectClosed() {
        Self.log.notice("A move ended with its project closed")
        closed = nil
        finish()
    }

    private func fail(_ step: MoveStep, reason: String, output: String? = nil) {
        guard !cancelled else { return }
        giveBackTabs()
        model?.failed(step, reason: reason, output: output)
        finish()
    }

    // MARK: - The sidebar's row

    private func mark(share: Double?) {
        places?.machines?.marks.moves[route.workspace.path.path] = MoveMark(target: route.to, share: share)
    }

    private func finish() {
        places?.machines?.marks.moves[route.workspace.path.path] = nil
        ended()
    }
}
