import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol SetupsEngine: AreaEngine {
    var setups: EngineSetups { get }
    var creations: WorkspaceCreations { get }

    func isOpen(_ connection: ObjectIdentifier) -> Bool
    func publish(_ body: HostEventBody, key: String)
}

extension HostEngine: SetupsEngine {}

final class EngineSetups {
    private let projects: EngineProjects
    private var told: [(connection: ObjectIdentifier, setups: [SetupOfWorkspace])] = []
    private(set) var shown: [UUID: SetupOfWorkspace] = [:]
    private var isLookQueued = false

    init(projects: EngineProjects) {
        self.projects = projects
    }

    var snapshot: JSONValue {
        let listed = shown.values.sorted { $0.id.uuidString < $1.id.uuidString }
        return (try? JSONValue(encoding: listed)) ?? .null
    }

    func take(_ setups: [SetupOfWorkspace], from connection: ObjectIdentifier, on engine: isolated some SetupsEngine) {
        told.removeAll { $0.connection == connection }
        if engine.isOpen(connection) { told.append((connection, setups)) }
        changed(on: engine)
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
        while let root = engine.creations.starts.setups.values.map(\.start.project).first(where: { ids[$0] == nil }) {
            ids.updateValue(await projects.project(at: root)?.id, forKey: root)
        }
        isLookQueued = false
        var now = Dictionary(told.flatMap(\.setups).map { ($0.id, $0) }) { _, last in last }
        for child in engine.creations.starts.setups.values {
            guard let id = child.start.workspaceID, let project = ids[child.start.project] ?? nil else { continue }
            now[id] = SetupOfWorkspace(project: project, id: id, setup: child.setup)
        }
        let before = shown
        shown = now
        for (id, setup) in now where before[id] != setup { engine.publish(.setup(setup), key: id.uuidString) }
        for id in before.keys where now[id] == nil { engine.publish(.setupGone, key: id.uuidString) }
    }
}

extension HostEngine {
    func setupsChanged() { setups.changed(on: self) }

    func tellSetups(_ told: [ToldSetup], from connection: ObjectIdentifier) async {
        var known: [SetupOfWorkspace] = []
        for setup in told {
            var id = setup.id
            if id == nil { id = await workspaceID(at: setup.folder) }
            guard let id else { continue }
            known.append(SetupOfWorkspace(project: setup.project, id: id, setup: setup.setup))
        }
        setups.take(known, from: connection, on: self)
    }

    func act(_ action: WorkspaceSetup.Action, onSetupOf found: WorkspaceAddresses.Found) async throws(HostError) {
        guard found.workspace.isWorkspace, let id = found.workspace.id else { throw .notFound }
        if creations.starts.setups[found.workspace.key] != nil {
            return try creations.act(action, onSetupAt: found.workspace.key, on: self)
        }
        guard setups.shown[id]?.setup.actions.contains(action) == true else { throw .refused(.setupMovedOn) }
        let act = WorkspaceToolApply.ActOnSetup(
            id: UUID(),
            project: found.project.root,
            workspace: found.workspace.path,
            action: action
        )
        switch await toolApplies.ask(.actOnSetup(act), on: self) {
        case .told(.setupActedOn(true)): return
        case .told: throw .refused(.setupMovedOn)
        case .silent, .nobody: throw .refused(.windowGone)
        }
    }
}
