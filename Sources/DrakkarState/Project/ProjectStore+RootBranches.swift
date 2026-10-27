import DrakkarCore
import Foundation

/// The branches of a folder of several repositories as the title bar's branch button and menu show them.
extension ProjectStore {
    /// The project's name among the repositories of a folder of several, for the git windows to say which
    /// one they act on; `nil` for a project of one.
    package var repositoryName: String? {
        if owner != nil { return project.root.lastPathComponent }
        return repository.projects.first(where: \.isRoot)?.name
    }

    /// Commits to push: in every repository of a folder of several, else in the main checkout.
    package var totalAhead: Int {
        let repositories = rootRepositories
        return repositories.isEmpty ? ahead : repositories.reduce(0) { $0 + $1.store.ahead }
    }

    /// Commits to pull: in every repository of a folder of several, else in the main checkout.
    package var totalBehind: Int {
        let repositories = rootRepositories
        return repositories.isEmpty ? behind : repositories.reduce(0) { $0 + $1.store.behind }
    }

    /// The tooltip of the branch button of a folder of several: `Every project is on main`, or which projects
    /// are on another branch than most; `nil` for a project of one.
    package var branchSummaryHint: String? {
        Self.branchHint(rootRepositories.map { ($0.project.name, $0.store.mainName) })
    }

    /// `Every project is on main` when all `branches` are one, else `admin is on legacy-ui, …` for each
    /// project off the branch most are on (the first such of a tie); `nil` for no projects.
    static func branchHint(_ branches: [(project: String, branch: String)]) -> String? {
        guard let first = branches.first else { return nil }
        var counts: [String: Int] = [:]
        for entry in branches {
            counts[entry.branch, default: 0] += 1
        }
        guard counts.count > 1 else { return "Every project is on \(first.branch)" }
        // `max(by:)` keeps the first of equal elements.
        let most = branches.map(\.branch).max { counts[$0, default: 0] < counts[$1, default: 0] } ?? first.branch
        return branches.filter { $0.branch != most }.map { "\($0.project) is on \($0.branch)" }
            .joined(separator: ", ")
    }

    /// Whether Push… of the project's own branch has nothing to send: it tracks an upstream it is not ahead of.
    package var isUpToDateWithUpstream: Bool {
        guard case .tracking = upstream else { return false }
        return ahead == 0
    }
}
