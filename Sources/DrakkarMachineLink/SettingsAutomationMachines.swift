import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Tells Settings › Automations which machine each automation runs on, which ones move and which machines cannot run
/// commands without a sandbox, and makes the move Where to run asks for.
@MainActor
package final class SettingsAutomationMachines {
    private weak var app: AppStore?
    private weak var machines: ServerMachines?
    private weak var settings: SettingsModel?
    /// Open terminal on <machine> of a move: a shell there, in the project's place when it has one; false when nothing
    /// opened.
    package var openShell: (_ machine: String, _ project: URL?) -> Bool = { _, _ in false }
    private var model: AutomationMachines?
    private var loop: ObservationLoop?
    /// The moves under way, by the automation's row: a move goes on after its sheet closed.
    private var runners: [String: AutomationMoveRunner] = [:]

    /// - Parameters:
    ///   - app: The app's state.
    ///   - machines: The servers as the screens show them.
    ///   - settings: The Settings window's model.
    package init(app: AppStore, machines: ServerMachines, settings: SettingsModel) {
        self.app = app
        self.machines = machines
        self.settings = settings
    }

    /// Gives Settings the machines of the automations, and tells it again whenever they change.
    package func start() {
        guard let machines else { return }
        let model = AutomationMachines(machines: machines.model)
        model.makeMove = { [weak self] row, name, target in self?.makeMove(row, named: name, to: target) }
        model.refusal = { [weak self] row, name in self?.refusal(of: row, named: name) }
        model.setKey = { [weak settings] connection, machine in
            settings?.page = .connections
            settings?.connectionsPage.select(connection)
            settings?.connectionsPage.dialog = .machineKey(connection: connection, machine: machine)
        }
        self.model = model
        settings?.automationMachines = model
        settings?.chooseMachineFile = { [weak self] machine, typed, chosen in
            self?.chooseKeyFile(on: machine, from: typed, chosen)
        }
        loop = ObservationLoop { [weak self] in self?.tell() }
    }

    /// Choose… of Key on <machine>: the picker of the files of that server alone over Settings, from the folder of the
    /// path typed (`~/.ssh/` for none), its Choose handing back the file's path.
    private func chooseKeyFile(on machine: String, from typed: String, _ chosen: @escaping (String) -> Void) {
        guard let app, let machines, let summary = machines.model.servers.first(where: { $0.name == machine }) else {
            return
        }
        let browser = RemoteFolders(app: app, machines: machines, includesFiles: true)
        let path = typed.trimmingCharacters(in: .whitespaces)
        let picker = RemoteFolderModel(
            servers: [summary],
            machine: machine,
            path: path.isEmpty ? Self.keysFolder : PlaceSheets.folder(holding: path),
            browser: browser,
            picksFile: true,
            choose: chosen
        )
        browser.model = picker
        let card = MachineSheets.card(of: picker)
        // The card holds the picker, the picker its browser.
        let close = picker.onClose
        picker.onClose = { [browser] in
            close()
            _ = browser
        }
        machines.kit.show(card)
        picker.load()
    }

    /// Where a server's SSH keys are.
    private static let keysFolder = "~/.ssh/"

    private func tell() {
        guard let app, let model else { return }
        var places: [String: String] = [:]
        for (row, host) in app.automations.rowMachines {
            if let name = app.machines.serverName(of: host) { places[row] = name }
        }
        if model.places != places { model.places = places }
        let keyless = Self.keyless(app)
        if model.keyless != keyless { model.keyless = keyless }
        // The machines' health follows what their hosts tell of their sandboxes.
        _ = machines?.model.servers
        let lacking = machines?.noSandbox ?? []
        if model.noSandbox != lacking { model.noSandbox = lacking }
    }

    /// The move of the automation in `row` to the machine `target`; `nil` when a machine of it is not known.
    private func makeMove(_ row: String, named name: String, to target: String) -> MoveAutomationModel? {
        guard let app, let machines, let model, let automation = app.automations.entry(slug: row)?.automation
        else { return nil }
        let thisMac = machines.model.thisMac.name
        let source = app.automations.machine(ofRow: row)
        let sourceName = source.flatMap(app.machines.serverName(of:)) ?? thisMac
        guard let sourceClient = client(of: source, app), let to = machine(named: target, thisMac: thisMac, app)
        else { return nil }
        let project = automation.projectPath.flatMap { app.projectRoot(ofPlaceAt: $0, on: source) }
        let route = AutomationMoveRunner.Route(
            row: row,
            slug: app.automations.folderName(ofRow: row),
            automation: automation,
            from: sourceName,
            to: target,
            source: source,
            target: to.host,
            sourceClient: sourceClient,
            targetClient: to.client,
            project: project
        )
        var facts = AutomationMoveFacts(automation: name, from: sourceName, to: target)
        if let project, app.placePath(ofProjectAt: project, on: to.host) == nil {
            facts.cloneProject = project.lastPathComponent
        }
        facts.targetWithoutSystemd = machines.model.details[target]?.noSystemd == true
        let blockerNow: @MainActor () -> MoveBlocker? = { [weak self, weak app, weak machines] in
            guard let self, let app, let machines else { return nil }
            return Self.blocker(of: machines.model.machine(named: target)?.health)
                ?? self.connectionsBlocker(of: automation, to: target, app)
        }
        facts.blocker = blockerNow()
        let runner = AutomationMoveRunner(route: route, app: app, machines: model, perform: machines.model.perform)
        runner.openShell = openShell
        let sheet = MoveAutomationModel(facts: facts, mover: runner)
        runner.model = sheet
        runners[row] = runner
        runner.onEnded = { [weak self, weak runner] arrived in
            if let runner, self?.runners[row] === runner { self?.runners[row] = nil }
            // The selection follows the automation to its row on the machine it went to.
            guard let arrived, let page = self?.settings?.automationsPage else { return }
            if page.selection?.slug == row { page.select(slug: arrived) }
        }
        // Reconnect or Sign in again… lifts the blocker it opened with.
        runner.followBlockers(blockerNow)
        // No room on the machine it goes to keeps it from starting, as a workspace's move.
        runner.startRoomCheck()
        // The runs move too: the sheet counts them once its machine told.
        Task { [weak sheet, weak app] in
            guard let count = await app?.automations.runs(of: automation.id).count, let sheet else { return }
            var told = sheet.facts
            told.runs = count
            sheet.update(told)
        }
        return sheet
    }

    /// The first SSH connection each automation on a server takes, as a tool or for its scripts, that has no key on
    /// that server, by the automation's row.
    static func keyless(_ app: AppStore) -> [String: String] {
        let snapshot = app.connections.snapshot
        var held: [String: String] = [:]
        for (row, host) in app.automations.rowMachines {
            guard let automation = app.automations.entry(slug: row)?.automation else { continue }
            var names = automation.tools.compactMap { name -> String? in
                guard case .mcp(let server, _)? = AgentHeadlessTool(name: name, folders: snapshot.folderNames) else {
                    return nil
                }
                return server
            }
            if let secret = automation.secretFrom { names.append(secret) }
            let missing = names.first { name in
                guard case .ssh(let server)? = snapshot.entry(named: name)?.allowed?.kind else { return false }
                return server.machineKeys[host.rawValue] == nil
            }
            if let missing { held[row] = missing }
        }
        return held
    }

    /// Why the automation in `row` can't move now, known before a move: a run of it goes on, or a question of it waits
    /// for an answer in the Inbox; the machine refuses the export of either as well.
    private func refusal(of row: String, named name: String) -> AutomationMoveProblem? {
        guard let app, let id = app.automations.entry(slug: row)?.automation?.id else { return nil }
        if !app.automations.runningRuns(of: id).isEmpty { return .runsNow(row, name: name) }
        let asks = app.inbox.items.contains { item in
            guard item.automationID == id, item.archivedAt == nil, case .question(_, nil) = item.kind else {
                return false
            }
            return true
        }
        return asks ? .waitsForAnswer(row, name: name) : nil
    }

    /// The client of the host of `server`, this Mac's for `nil`; `nil` for a server not known.
    private func client(of server: HostID?, _ app: AppStore) -> HostClient? {
        guard let server else { return app.machines.thisMac.client }
        return app.machines.serverName(of: server).flatMap { app.machines.link(of: $0)?.client }
    }

    /// The machine named `name`, as a move reaches it.
    private func machine(named name: String, thisMac: String, _ app: AppStore) -> (host: HostID?, client: HostClient)? {
        guard name != thisMac else { return (nil, app.machines.thisMac.client) }
        guard let host = app.machines.server(named: name)?.hostId.map(HostID.init(rawValue:)),
            let client = app.machines.link(of: name)?.client
        else { return nil }
        return (host, client)
    }

    /// What keeps the move of `automation` to the server `target` from starting for its connections: it uses some,
    /// and the user turned that server's sync off, so its runs there would go without them.
    private func connectionsBlocker(of automation: Automation, to target: String, _ app: AppStore) -> MoveBlocker? {
        guard let server = app.machines.server(named: target), !server.syncConnections,
            !app.connections.connections(usedBy: automation).isEmpty
        else { return nil }
        return .connectionsOff
    }

    /// What keeps a move to a machine of `health` from starting.
    static func blocker(of health: MachineHealth?) -> MoveBlocker? {
        switch health {
        case .offline(let since)?: .offline(since: since)
        case .failed(.signInExpired)?: .signedOut
        default: nil
        }
    }
}
