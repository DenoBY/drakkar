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
        guard let most = mostCommon(branches.map(\.branch)) else { return nil }
        let off = branches.filter { $0.branch != most }
        guard !off.isEmpty else { return "Every project is on \(most)" }
        return off.map { "\($0.project) is on \($0.branch)" }.joined(separator: ", ")
    }

    /// `main` when all `branches` are one, else the one most are on (the first of a tie) and how many others,
    /// such as `main +2`; `nil` for no branches.
    static func branchSummary(_ branches: [String]) -> String? {
        guard let most = mostCommon(branches) else { return nil }
        let others = Set(branches).count - 1
        return others == 0 ? most : "\(most) +\(others)"
    }

    /// The branch most of `branches` are on, the first of a tie; `nil` for none.
    private static func mostCommon(_ branches: [String]) -> String? {
        var counts: [String: Int] = [:]
        for branch in branches {
            counts[branch, default: 0] += 1
        }
        // `max(by:)` keeps the first of equal elements.
        return branches.max { counts[$0, default: 0] < counts[$1, default: 0] }
    }

    /// Whether Push… of the project's own branch has nothing to send: it tracks an upstream it is not ahead of.
    package var isUpToDateWithUpstream: Bool {
        guard case .tracking = upstream else { return false }
        return ahead == 0
    }
}
