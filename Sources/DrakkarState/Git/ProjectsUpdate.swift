import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What a git action across the projects of a folder of several did in each, for one notice.
package struct ProjectsReport: Sendable, Hashable {
    /// How the action went in one project.
    package enum Outcome: Sendable, Hashable {
        /// The project changed: commits came in, a branch was made.
        case changed
        /// Nothing to do: the branch was up to date.
        case unchanged
        /// The action changed the project, but its uncommitted changes stay in this stash commit.
        case keptStash(String)
        case failed
    }

    /// One project's line: `web: Updated main: 3 commits, 2 files`.
    package struct Line: Sendable, Hashable {
        package var project: String
        package var text: String
        package var outcome: Outcome

        package init(project: String, text: String, outcome: Outcome) {
            self.project = project
            self.text = text
            self.outcome = outcome
        }

        /// The line as the notice shows it.
        package var shown: String { "\(project): \(text)" }
    }

    package var title: String
    /// The projects in the order they were done.
    package var lines: [Line]

    package init(title: String, lines: [Line]) {
        self.title = title
        self.lines = lines
    }

    /// The lines of the projects where the action went through or had nothing to do.
    package var doneLines: [Line] {
        lines.filter { $0.outcome != .failed }
    }

    /// The lines of the projects where it failed.
    package var failedLines: [Line] {
        lines.filter { $0.outcome == .failed }
    }

    /// True when a project failed or keeps uncommitted changes in a stash: the notice is a warning.
    package var needsAttention: Bool {
        lines.contains { line in
            switch line.outcome {
            case .failed, .keptStash: true
            case .changed, .unchanged: false
            }
        }
    }
}

/// The one question of Update all projects for the projects whose branch has diverged: Merge or Rebase for all.
@Observable
package final class DivergedUpdate {
    package let projects: [String]
    package var mode: UpdateMode

    package init(projects: [String], mode: UpdateMode) {
        self.projects = projects
        self.mode = mode
    }

    /// `In 2 projects the branch has diverged: api, web`.
    package var text: String {
        "In \(GitText.count(projects.count, "project")) the branch has diverged: \(projects.joined(separator: ", "))"
    }
}

/// Update all projects ⌥⌘T of a folder of several repositories: Update project in each, one after another.
@MainActor
package enum ProjectsUpdate {
    /// Fetches each repository and fast-forwards its main checkout's branch to its upstream, as Update project does;
    /// the branches that went their own way wait for one Merge or Rebase for all of them.
    ///
    /// - Parameters:
    ///   - repositories: The projects, in the order they are updated.
    ///   - details: Upstream and range reads.
    ///   - choose: Asks once, after the others are done, how to update the projects whose branch has commits on both
    ///     sides; `nil` leaves them as they are. Not asked when none has.
    /// - Returns: What happened in each project; one that cannot be updated, such as one without an upstream,
    ///   is a failed line and the others go on.
    package static func run(
        _ repositories: [RootRepository],
        details: any GitDetails,
        choose: (_ diverged: [String]) async -> UpdateMode?
    ) async -> ProjectsReport {
        var lines: [ProjectsReport.Line] = []
        var diverged: [(store: UpdateStore, name: String)] = []
        for repository in repositories {
            let store = UpdateStore(project: repository.store, details: details)
            let name = repository.project.name
            if let line = await fastForward(store, name: name) {
                lines.append(line)
            } else {
                diverged.append((store, name))
            }
        }
        if !diverged.isEmpty {
            let mode = await choose(diverged.map(\.name))
            for (store, name) in diverged {
                guard let mode else {
                    lines.append(ProjectsReport.Line(project: name, text: notUpdated(store), outcome: .failed))
                    continue
                }
                store.mode = mode
                lines.append(await update(store, name: name))
            }
        }
        return ProjectsReport(title: title(of: lines), lines: lines)
    }

    /// Fetches and fast-forwards one project.
    ///
    /// - Returns: The project's line; `nil` when its branch has commits on both sides.
    private static func fastForward(_ store: UpdateStore, name: String) async -> ProjectsReport.Line? {
        switch await store.start() {
        case .diverged:
            return nil
        case .cannotUpdate, .failed:
            return failedLine(store, name: name)
        case .fastForward:
            switch await store.fastForward() {
            case .updated(let report): return line(report, name: name)
            case .diverged: return nil
            case .failed: return failedLine(store, name: name)
            }
        }
    }

    private static func update(_ store: UpdateStore, name: String) async -> ProjectsReport.Line {
        guard let report = await store.update() else { return failedLine(store, name: name) }
        return line(report, name: name)
    }

    private static func line(_ report: GitActionReport, name: String) -> ProjectsReport.Line {
        if let stash = report.keptStash {
            return ProjectsReport.Line(project: name, text: report.title, outcome: .keptStash(stash))
        }
        return ProjectsReport.Line(
            project: name,
            text: report.title,
            outcome: report.showsCommits ? .changed : .unchanged
        )
    }

    private static func failedLine(_ store: UpdateStore, name: String) -> ProjectsReport.Line {
        let reason = store.operation.map { OperationText.sentence($0) } ?? store.error ?? "Nothing to update from"
        return ProjectsReport.Line(project: name, text: reason, outcome: .failed)
    }

    /// `Not updated: main has diverged from origin/main`.
    private static func notUpdated(_ store: UpdateStore) -> String {
        "Not updated: \(store.branch ?? "HEAD") has diverged from \(store.upstream ?? "its upstream")"
    }

    /// `Updated 2 of 5 projects`, `Every project is up to date`, or `No project updated` when the rest failed.
    static func title(of lines: [ProjectsReport.Line]) -> String {
        let updated = lines.filter { $0.outcome != .unchanged && $0.outcome != .failed }.count
        if updated > 0 { return "Updated \(updated) of \(GitText.count(lines.count, "project"))" }
        return lines.contains { $0.outcome == .failed } ? "No project updated" : "Every project is up to date"
    }
}
