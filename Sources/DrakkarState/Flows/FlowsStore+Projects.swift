import DrakkarModel
import Foundation

/// Which projects use which flow, as Settings › Flows shows and changes it.
extension FlowsStore {
    /// Roots of the projects that name `slug` as their own flow; the default flow's other projects
    /// are not among them.
    package func projectRoots(following slug: String) -> [URL] {
        (app?.preferencesOfFlows.projectRoots(namingFlow: slug) ?? []).filter { assignedFlow(forProject: $0) == slug }
    }

    /// Names of the projects that name `slug` as their own flow.
    package func projectNames(following slug: String) -> [String] {
        projectRoots(following: slug).map(projectName)
    }

    /// The projects the Projects… list of `slug` offers: open and recent ones, and every project
    /// that names it.
    ///
    /// A tick means the project adds the flow to the default flow; in the default flow's list, every
    /// project without a flow of its own is ticked.
    package func projectChoices(for slug: String) -> [FlowProjectChoice] {
        var seen: Set<String> = []
        var roots: [URL] = []
        let candidates =
            (app?.windowsApp.projects.map(\.project.root) ?? []) + (app?.knownProjectsList.all.map(\.root) ?? [])
            + projectRoots(following: slug)
        for root in candidates where seen.insert(PathKey.normalized(root)).inserted {
            roots.append(root)
        }
        let isDefault = slug == defaultFlow?.slug
        return roots.map { root in
            let own = ownFlow(forProject: root)
            let ticked = isDefault ? own == nil : own?.slug == slug
            // Every project runs the default flow, its own flow added: the default flow's list says "Default only" on
            // its ticked rows too.
            let base = defaultFlow?.name ?? Flow.firstName
            let note = ticked && !isDefault ? "" : own.map { "\(base) + \($0.name)" } ?? "\(base) only"
            return FlowProjectChoice(
                root: root,
                name: projectName(root),
                isTicked: ticked,
                note: note,
                canToggle: !(isDefault && ticked)
            )
        }
    }

    /// Ticks or unticks the project at `root` in the Projects… list of `slug`.
    ///
    /// A ticked project adds `slug` to the default flow, an unticked one runs the default alone again. In the default
    /// flow's list a tick takes the project back to the default without naming it, so it follows
    /// whichever flow is the default later; a ticked project there stays.
    package func toggleProject(_ root: URL, in slug: String) {
        if slug == defaultFlow?.slug {
            if ownFlow(forProject: root) != nil { setFlow(nil, forProject: root) }
            return
        }
        setFlow(assignedFlow(forProject: root) == slug ? nil : slug, forProject: root)
    }

    /// The flow the project at `root` adds to the default, `nil` when it runs the default alone.
    func ownFlow(forProject root: URL) -> Flow? {
        guard let flow = assignedFlow(forProject: root).flatMap(flow(_:)), flow.slug != defaultFlow?.slug else {
            return nil
        }
        return flow
    }

    /// The slugs of the flows more than one project has as its own: an agent changes only its project's own flow,
    /// and only while no other project has it.
    ///
    /// A project counts once over its checkouts: this Mac's and those on servers whose preferences the app read.
    var sharedFlows: Set<String> {
        guard let app else { return [] }
        let base = defaultFlow?.slug
        var owners: [String: Set<String>] = [:]
        for choice in app.preferencesOfFlows.flowChoices() where choice.flow != base {
            owners[choice.flow, default: []].insert(projectKey(choice.root, on: choice.host))
        }
        return Set(owners.filter { $0.value.count > 1 }.keys)
    }

    /// One key for every checkout of a project Drakkar knows: its root here; else the checkout's own.
    private func projectKey(_ root: URL, on host: HostID?) -> String {
        let key = PathKey.normalized(root)
        let known = app?.knownProjectsList.all.first { project in
            guard let host else { return PathKey.normalized(project.root) == key }
            return project.places.contains { $0.hostId == host && PathKey.normalized($0.path) == key }
        }
        return known.map { PathKey.normalized($0.root) } ?? "\(host?.rawValue ?? ""):\(key)"
    }

    private func projectName(_ root: URL) -> String {
        let key = PathKey.normalized(root)
        let known =
            app?.windowsApp.projects.first { PathKey.normalized($0.project.root) == key }?.project
            ?? app?.knownProjectsList.all.first { PathKey.normalized($0.root) == key }
        return known?.name ?? root.lastPathComponent
    }
}

/// The flow a project's checkout names as its own.
struct FlowChoice {
    /// The checkout's folder on its machine.
    let root: URL
    /// The server it is on, `nil` for this Mac.
    let host: HostID?
    /// The flow's slug.
    let flow: String
}
