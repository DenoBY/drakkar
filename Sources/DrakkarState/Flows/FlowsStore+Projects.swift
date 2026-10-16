import DrakkarCore
import Foundation

/// Which projects use which flow, as Settings › Flows shows and changes it.
extension FlowsStore {
    /// Roots of the projects that name `slug` as their own flow; the default flow's other projects
    /// are not among them.
    package func projectRoots(following slug: String) -> [URL] {
        (app?.projectRoots(namingFlow: slug) ?? []).filter { assignedFlow(forProject: $0) == slug }
    }

    /// Names of the projects that name `slug` as their own flow.
    package func projectNames(following slug: String) -> [String] {
        projectRoots(following: slug).map(projectName)
    }

    /// The projects the Projects… list of `slug` offers: open and recent ones, and every project
    /// that names it.
    ///
    /// A tick means the project is on the flow; in the default flow's list, every project without
    /// a flow of its own is ticked.
    package func projectChoices(for slug: String) -> [FlowProjectChoice] {
        var seen: Set<String> = []
        var roots: [URL] = []
        let candidates =
            (app?.projects.map(\.project.root) ?? []) + (app?.knownProjects.map(\.root) ?? [])
            + projectRoots(following: slug)
        for root in candidates where seen.insert(PathKey.normalized(root)).inserted {
            roots.append(root)
        }
        let isDefault = slug == defaultFlow?.slug
        return roots.map { root in
            let own = ownFlow(forProject: root)
            let ticked = isDefault ? own == nil : own?.slug == slug
            // Board v193: the default flow's list says "uses Default" on its ticked rows too.
            let note =
                ticked && !isDefault
                ? "" : own.map { "own: \($0.name)" } ?? "uses \(defaultFlow?.name ?? Flow.firstName)"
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
    /// A ticked project follows `slug`, an unticked one the default flow again. In the default
    /// flow's list a tick takes the project back to the default without naming it, so it follows
    /// whichever flow is the default later; a ticked project there stays.
    package func toggleProject(_ root: URL, in slug: String) {
        if slug == defaultFlow?.slug {
            if ownFlow(forProject: root) != nil { setFlow(nil, forProject: root) }
            return
        }
        setFlow(assignedFlow(forProject: root) == slug ? nil : slug, forProject: root)
    }

    /// The flow the project at `root` names other than the default, `nil` when it follows the default.
    private func ownFlow(forProject root: URL) -> Flow? {
        guard let flow = assignedFlow(forProject: root).flatMap(flow(_:)), flow.slug != defaultFlow?.slug else {
            return nil
        }
        return flow
    }

    private func projectName(_ root: URL) -> String {
        let key = PathKey.normalized(root)
        let known =
            app?.projects.first { PathKey.normalized($0.project.root) == key }?.project
            ?? app?.knownProjects.first { PathKey.normalized($0.root) == key }
        return known?.name ?? root.lastPathComponent
    }
}

extension FlowsStore {
    /// `url`, or the nearest folder above it that exists: what Reveal in Finder shows of a flow file
    /// that is gone.
    package func nearestExisting(to url: URL) -> URL {
        guard let files = app?.services.files else { return url }
        var target = url
        // Bounded by the depth of the path; `/` always exists.
        for _ in url.pathComponents {
            if files.kind(of: target) != nil { return target }
            target = target.deletingLastPathComponent()
        }
        return target
    }
}
