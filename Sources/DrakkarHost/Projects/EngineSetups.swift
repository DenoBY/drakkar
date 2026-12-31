import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol SetupsEngine: AreaEngine {
    var setups: EngineSetups { get }
    var childSetups: [String: ChildSetup] { get }

    func isOpen(_ connection: ObjectIdentifier) -> Bool
    func publish(_ body: HostEventBody, key: String)
    func workspaceID(at folder: URL) async -> UUID?
    func act(_ action: WorkspaceSetup.Action, onChildSetupAt key: String, by device: HostEngine.DeviceID?)
        throws(HostError)
    func askWindow(toActOnSetup act: WorkspaceToolApply.ActOnSetup) async throws(HostError)
}

extension SetupsEngine {
    func setupsChanged() { setups.changed(on: self) }

    func tellSetups(_ told: [ToldSetup], from connection: ObjectIdentifier) async {
        await setups.take(told, from: connection, on: self)
    }

    func act(
        _ action: WorkspaceSetup.Action,
        onSetupOf found: WorkspaceAddresses.Found,
        by device: HostEngine.DeviceID?
    ) async throws(HostError) {
        try await setups.act(action, onSetupOf: found, by: device, on: self)
    }
}

extension HostEngine: SetupsEngine {
    var setups: EngineSetups { awayFromTabs.setups }

    var childSetups: [String: ChildSetup] { creations.starts.setups }

    func folderName(of setup: SetupOfWorkspace) -> String? { setups.folderName(of: setup) }

    func projectName(of setup: SetupOfWorkspace) -> String? { setups.projectName(of: setup) }

    func act(_ action: WorkspaceSetup.Action, onChildSetupAt key: String, by device: DeviceID?) throws(HostError) {
        try creations.act(action, onSetupAt: key, by: device, on: self)
    }

    func askWindow(toActOnSetup act: WorkspaceToolApply.ActOnSetup) async throws(HostError) {
        try await toolApplies.askWindow(toActOnSetup: act, on: self)
    }
}

final class EngineSetups {
    private let projects: EngineProjects
    private var told: [(connection: ObjectIdentifier, setups: [SetupOfWorkspace])] = []
    private var folderNames: [UUID: String] = [:]
    private var projectNames: [ProjectID: String] = [:]
    private(set) var shown: [UUID: SetupOfWorkspace] = [:]
    private var isLookQueued = false

    init(projects: EngineProjects) {
        self.projects = projects
    }

    func folderName(of setup: SetupOfWorkspace) -> String? { folderNames[setup.id] }

    func projectName(of setup: SetupOfWorkspace) -> String? { projectNames[setup.project] }

    var snapshot: JSONValue {
        let listed = shown.values.sorted { $0.id.uuidString < $1.id.uuidString }
        return (try? JSONValue(encoding: listed)) ?? .null
    }

    func take(_ setups: [ToldSetup], from connection: ObjectIdentifier, on engine: isolated some SetupsEngine) async {
        var known: [SetupOfWorkspace] = []
        for setup in setups {
            var id = setup.id
            if id == nil { id = await engine.workspaceID(at: setup.folder) }
            guard let id else { continue }
            known.append(SetupOfWorkspace(project: setup.project, id: id, setup: setup.setup))
            folderNames[id] = setup.folder.lastPathComponent
            projectNames[setup.project] = (try? await projects.project(setup.project))?.name
        }
        told.removeAll { $0.connection == connection }
        if engine.isOpen(connection) { told.append((connection, known)) }
        changed(on: engine)
    }

    func act(
        _ action: WorkspaceSetup.Action,
        onSetupOf found: WorkspaceAddresses.Found,
        by device: HostEngine.DeviceID?,
        on engine: isolated some SetupsEngine
    ) async throws(HostError) {
        guard found.workspace.isWorkspace, let id = found.workspace.id else { throw .notFound }
        if engine.childSetups[found.workspace.key] != nil {
            return try engine.act(action, onChildSetupAt: found.workspace.key, by: device)
        }
        guard shown[id]?.setup.actions.contains(action) == true else { throw .refused(.setupMovedOn) }
        let act = WorkspaceToolApply.ActOnSetup(
            id: UUID(),
            project: found.project.root,
            workspace: found.workspace.path,
            action: action,
            device: device?.rawValue
        )
        try await engine.askWindow(toActOnSetup: act)
    }

    func connectionGone(_ connection: ObjectIdentifier, on engine: isolated some SetupsEngine) {
        guard told.contains(where: { $0.connection == connection }) else { return }
        told.removeAll { $0.connection == connection }
        changed(on: engine)
    }

    func changed(on engine: isolated some SetupsEngine) {
        guard !isLookQueued else { return }
        isLookQueued = true
        engine.background.run { [weak engine] in
            await engine?.isolated { await $0.setups.look(on: $0) }
        }
    }

    private func look(on engine: isolated some SetupsEngine) async {
        var ids: [URL: ProjectID?] = [:]
        while let root = engine.childSetups.values.map(\.start.project).first(where: { ids[$0] == nil }) {
            let project = await projects.project(at: root)
            ids.updateValue(project?.id, forKey: root)
            if let project { projectNames[project.id] = project.name }
        }
        isLookQueued = false
        var now = Dictionary(told.flatMap(\.setups).map { ($0.id, $0) }) { _, last in last }
        for child in engine.childSetups.values {
            guard let id = child.start.workspaceID, let project = ids[child.start.project] ?? nil else { continue }
            now[id] = SetupOfWorkspace(project: project, id: id, setup: child.setup)
            folderNames[id] = child.start.workspace.path.lastPathComponent
        }
        folderNames = folderNames.filter { now[$0.key] != nil }
        let before = shown
        shown = now
        for (id, setup) in now where before[id] != setup { engine.publish(.setup(setup), key: id.uuidString) }
        for id in before.keys where now[id] == nil { engine.publish(.setupGone, key: id.uuidString) }
    }
}
