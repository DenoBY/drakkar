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
    package func projectChoices(for slug: String) -> [FlowProjectChoice] {
        var seen: Set<String> = []
        var roots: [URL] = []
        let candidates =
            (app?.projects.map(\.project.root) ?? []) + (app?.knownProjects.map(\.root) ?? [])
            + projectRoots(following: slug)
        for root in candidates where seen.insert(PathKey.normalized(root)).inserted {
            roots.append(root)
        }
        return roots.map { root in
            let assigned = assignedFlow(forProject: root)
            let ticked = assigned == slug
            let note: String
            if ticked {
                note = (root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
            } else {
                let followsDefault = assigned.flatMap(flow(_:)) == nil
                note = (flow(forProject: root)?.name ?? "") + (followsDefault ? " · default" : "")
            }
            return FlowProjectChoice(root: root, name: projectName(root), isTicked: ticked, note: note)
        }
    }

    /// Ticks or unticks the project at `root` in the Projects… list of `slug`: a ticked project
    /// follows `slug`, an unticked one the default flow again.
    package func toggleProject(_ root: URL, in slug: String) {
        setFlow(assignedFlow(forProject: root) == slug ? nil : slug, forProject: root)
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
