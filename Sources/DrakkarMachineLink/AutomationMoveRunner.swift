import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation

/// Runs the move of one automation for its sheet with ``AutomationMove``: clones its project first when the machine it
/// goes to lacks it, tells the sheet each step, and reads both machines' automations again once it ended.
@MainActor
final class AutomationMoveRunner: AutomationMoving {
    /// The two machines of a move and what the window knows of them.
    struct Route {
        /// The automation's row in Settings › Automations.
        var row: String
        /// Its folder's name on the machine it leaves.
        var slug: String
        var automation: Automation
        /// The machines as the user names them.
        var from: String
        var to: String
        /// The machines' servers, `nil` for this Mac.
        var source: HostID?
        var target: HostID?
        var sourceClient: HostClient
        var targetClient: HostClient
        /// The project's root on this Mac, `nil` for an automation of no project.
        var project: URL?
    }

    weak var model: MoveAutomationModel?
    private let route: Route
    private weak var app: AppStore?
    private weak var machines: AutomationMachines?
    private let perform: (MachineAction) -> Void
    private var run: Task<Void, Never>?
    /// The look at the room on the machine it goes to, while it lacks room.
    private var roomCheck: Task<Void, Never>?
    /// Follows what the machines tell of the target while the sheet waits for Move.
    private var blockers: AutomationMoveBlockers?
    /// The step running now, which a failure names.
    private var current: AutomationMoveStep?
    /// Told once the move ended, however it did, with the automation's row on the machine it went to when it moved.
    private let onEnded: (_ runner: AutomationMoveRunner, _ arrived: String?) -> Void
    /// Opens a shell on the machine named, in the project's place there when it has one; false when nothing opened.
    private let openShell: (_ machine: String, _ project: URL?) -> Bool

    private static let log = DrakkarLog(.machines)

    /// - Parameters:
    ///   - route: What moves where.
    ///   - app: The app's state.
    ///   - machines: The machines of Settings › Automations.
    ///   - perform: Runs an action on a machine, such as Reconnect.
    ///   - openShell: Opens a shell on the machine named, in the project's place there when it has one; false when
    ///     nothing opened.
    ///   - onEnded: Told once the move ended, however it did, with the automation's row on the machine it went to when
    ///     it moved.
    init(
        route: Route,
        app: AppStore,
        machines: AutomationMachines,
        perform: @escaping (MachineAction) -> Void,
        openShell: @escaping (_ machine: String, _ project: URL?) -> Bool,
        onEnded: @escaping (_ runner: AutomationMoveRunner, _ arrived: String?) -> Void
    ) {
        self.route = route
        self.app = app
        self.machines = machines
        self.perform = perform
        self.openShell = openShell
        self.onEnded = onEnded
    }

    // MARK: - AutomationMoving

    func move() {
        start()
    }

    func retry() {
        start()
    }

    func cancel() {
        run?.cancel()
    }

    func resolve(_ blocker: MoveBlocker) {
        switch blocker {
        case .offline: perform(.reconnect(route.to))
        case .signedOut(let agent): perform(.signIn(route.to, agent))
        case .notInstalled(let agent): perform(.installAgent(route.to, agent))
        // An automation's move does not look at this Mac's agents: its runs start them this Mac's way.
        case .signedOutHere, .notInstalledHere: break
        case .connectionsOff:
            // The consent saved, the connections follow by the sync's own run; the move need not wait for them.
            perform(.setSyncConnections(route.to, true))
            model?.unblocked()
        case .noSpace:
            // Open terminal on <machine>: the sheet goes once a shell opened there to free room in.
            guard openShell(route.to, route.project) else {
                Self.log.notice("Open terminal on the target of an automation's move: nothing opened")
                return
            }
            model?.onClose()
        }
    }

    func addOtherWays() {
        guard let project = route.project else { return }
        model?.onClose()
        perform(.addTo(project: project, machine: route.to))
    }

    // MARK: - Before the move

    /// Shows what the machines tell of the target as the sheet's blocker while it waits for Move, and reads the room
    /// again once their blocker lifted.
    func followBlockers(_ blocker: @escaping @MainActor () -> MoveBlocker?) {
        guard let model else { return }
        blockers = AutomationMoveBlockers(model: model, blocker: blocker) { [weak self] in self?.startRoomCheck() }
    }

    /// Starts the look at the room on the target, in place of the one under way.
    func startRoomCheck() {
        roomCheck?.cancel()
        roomCheck = Task { [weak self] in await self?.checkRoom() }
    }

    /// Tells the sheet no room on the machine the automation goes to as the blocker, before the move.
    ///
    /// It weighs what the move would send from the machine it leaves against the room the other has; while that
    /// lacks room, it reads it again until the sheet goes or the move starts. Another blocker, such as the target
    /// offline, goes first.
    func checkRoom() async {
        let bytes: Int
        do throws(HostError) {
            bytes = try await HostAutomations(client: route.sourceClient).exportSize(route.slug)
        } catch {
            // The move reads the automation itself; the sheet goes without the blocker.
            Self.log.error("An automation move's size failed", error: error)
            return
        }
        let needed = AutomationMove.room(forBytes: bytes)
        while let model, model.stage == .review, !Task.isCancelled {
            // The host keeps its automations under its home.
            let free = try? await HostPlaces(client: route.targetClient).info("~").freeBytes
            // Re-check after await: the move may have started, or the sheet gone.
            guard let model = self.model, model.stage == .review else { return }
            var facts = model.facts
            let lacks = free.map { $0 < needed } ?? false
            if lacks, let free, facts.blocker?.isNoSpace ?? true {
                facts.blocker = .noSpace(free: Self.size(free), needed: Self.size(needed))
            } else if facts.blocker?.isNoSpace == true {
                facts.blocker = nil
            }
            if facts != model.facts { model.update(facts) }
            guard lacks else { return }
            try? await Task.sleep(for: PlaceSheets.roomRecheck)
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - The move

    private func start() {
        guard run == nil, let app else { return }
        current = nil
        roomCheck?.cancel()
        blockers?.cancel()
        machines?.moving[route.row] = route.to
        let plan = makePlan(app)
        let move = AutomationMove(
            source: HostAutomations(client: route.sourceClient),
            target: HostAutomations(client: route.targetClient)
        )
        let tell: @Sendable (AutomationMoveProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.report(progress) }
        }
        run = Task { [weak self] in
            let outcome: Result<AutomationImport, AutomationMoveFailure>
            do throws(AutomationMoveFailure) {
                outcome = .success(try await move.run(plan, progress: tell))
            } catch {
                outcome = .failure(error)
            }
            await self?.ended(outcome)
        }
    }

    /// What goes: the project's place on the machine it goes to, or its clone when it has none.
    private func makePlan(_ app: AppStore) -> AutomationMovePlan {
        var plan = AutomationMovePlan(slug: route.slug)
        guard let project = route.project else { return plan }
        if let path = app.knownProjects.placePath(ofProjectAt: project, on: route.target) {
            plan.projectPath = path
            return plan
        }
        let client = route.targetClient
        let target = route.target
        let projectId = app.knownProjects.projectId(ofProjectAt: project)
        let addPlace: @MainActor @Sendable (String) -> Void = { [weak app] path in
            guard let target else { return }
            let place = ProjectPlace(hostId: target, path: URL(filePath: path, directoryHint: .isDirectory))
            app?.knownProjects.addPlace(place, toProjectAt: project)
        }
        let origin: @MainActor @Sendable () async -> String? = { [weak app] in
            await app?.knownProjects.origin(ofProjectAt: project)
        }
        plan.clone = { () async throws(HostError) -> String in
            guard let origin = await origin() else { throw .refused(.invalidRemote) }
            let place = try await HostPlaces(client: client).clone(
                projectId,
                origin: origin,
                at: "~/projects/\(project.lastPathComponent)"
            ) { _, _ in }
            let path = place.path.path(percentEncoded: false)
            await addPlace(path)
            return path
        }
        return plan
    }

    private func report(_ progress: AutomationMoveProgress) {
        guard let model, run != nil else { return }
        let step: AutomationMoveStep
        switch progress {
        case .cloning: step = .clone
        case .sending(let bytes):
            step = .send
            var facts = model.facts
            facts.size = Self.size(Int64(bytes))
            model.update(facts)
        case .importing: step = .importing
        case .deletingOnSource: step = .deleteOnSource
        }
        current = step
        model.started(step)
    }

    private func ended(_ outcome: Result<AutomationImport, AutomationMoveFailure>) async {
        run = nil
        machines?.moving[route.row] = nil
        var arrived: String?
        if case .success(let imported) = outcome {
            arrived = route.target.map { AutomationsStore.rowKey(imported.slug, on: $0) } ?? imported.slug
        }
        defer { onEnded(self, arrived) }
        await app?.reloadAutomations(on: route.source)
        await app?.reloadAutomations(on: route.target)
        switch outcome {
        case .success:
            model?.moved()
        case .failure(.cancelled):
            break
        case .failure(let failure):
            if let problem = problem(of: failure) {
                // What the machines answered that the user fixes in Settings: the sheet goes, the box under Where to
                // run says it.
                machines?.problem = problem
                model?.onClose()
            } else {
                model?.failed(reason(of: failure))
            }
        }
    }

    /// The box under Where to run of a refusal the user fixes there; `nil` for a failure the sheet tells.
    func problem(of failure: AutomationMoveFailure) -> AutomationMoveProblem? {
        let row = route.row
        let name = route.automation.name
        switch failure {
        case .source(.automationMove(.running)): return .runsNow(row, name: name)
        case .source(.automationMove(.waitsForAnswer)): return .waitsForAnswer(row, name: name)
        case .source(.automationMove(.changed)): return .changed(row, name: name)
        case .source(.automationMove(.tooLarge)), .target(.automationMove(.tooLarge)): return .tooLarge(row, name: name)
        case .target(.automationMove(.exists)): return .exists(row, name: name, on: route.to)
        default: return nil
        }
    }

    /// Why the move did not happen, after `Couldn't move: `.
    func reason(of failure: AutomationMoveFailure) -> String {
        let name = route.automation.name
        switch failure {
        case .source(.offline): return "\(route.from) disconnected during \(stepName)."
        case .target(.offline): return "\(route.to) disconnected during \(stepName)."
        case .clone(let error):
            return "\(route.to) couldn't clone \(route.project?.lastPathComponent ?? "the project"): "
                + ErrorText.of(error)
        case .keptOnBoth:
            return "\(name) is on \(route.from) and on \(route.to) now: delete it on one of them."
        case .source(let error), .target(let error): return ErrorText.of(error)
        case .cancelled: return "Cancelled."
        }
    }

    /// The running step as the sheet names it.
    private var stepName: String {
        switch current {
        case .clone?: "Clone"
        case .send?, nil: "Send"
        case .importing?: "Import"
        case .deleteOnSource?: "Delete"
        }
    }
}

/// Shows what the machines tell of the target of an automation's move, such as the target offline or its sign-in
/// expired, as its sheet's blocker while the sheet waits for Move: Reconnect or Sign in again… lifts it, and a target
/// lost meanwhile sets it.
///
/// No room, which only the look at the room sets, stays until another blocker takes its place: once a blocker of the
/// machines lifted, `lifted` runs to read the room again, which the target offline could not tell.
@MainActor
final class AutomationMoveBlockers {
    private var loop: ObservationLoop?

    /// - Parameters:
    ///   - model: The move's sheet.
    ///   - blocker: What keeps the move from starting as the machines tell now; it reads observable state.
    ///   - lifted: Runs when the blocker went.
    init(
        model: MoveAutomationModel,
        blocker: @escaping @MainActor () -> MoveBlocker?,
        lifted: @escaping @MainActor () -> Void
    ) {
        loop = ObservationLoop { [weak model] in
            let now = blocker()
            guard let model, model.stage == .review else { return }
            var facts = model.facts
            if let now {
                facts.blocker = now
            } else if facts.blocker?.isNoSpace != true {
                facts.blocker = nil
            }
            guard facts != model.facts else { return }
            model.update(facts)
            if facts.blocker == nil { lifted() }
        }
    }

    /// Stops following: the move started.
    func cancel() {
        loop?.cancel()
    }
}

extension MoveBlocker {
    /// True for no room on the target, which the look at the room sets and lifts.
    fileprivate var isNoSpace: Bool {
        if case .noSpace = self { return true }
        return false
    }
}
