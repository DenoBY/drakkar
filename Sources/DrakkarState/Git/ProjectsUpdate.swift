import DrakkarModel
import DrakkarServices
import Foundation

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

/// Update all projects ⌥⌘T of a folder of several repositories: Update project in each, one after another.
@MainActor
package enum ProjectsUpdate {
    /// Fetches each repository and brings its upstream into its main checkout's branch, as Update project does.
    ///
    /// - Parameters:
    ///   - repositories: The projects, in the order they are updated.
    ///   - details: Upstream and range reads.
    ///   - mode: Merge or rebase, the last Update choice.
    /// - Returns: What happened in each project; one that cannot be updated, such as one without an upstream,
    ///   is a failed line and the others go on.
    package static func run(
        _ repositories: [RootRepository],
        details: any GitDetails,
        mode: UpdateMode
    ) async -> ProjectsReport {
        var lines: [ProjectsReport.Line] = []
        for repository in repositories {
            let store = UpdateStore(project: repository.store, details: details, mode: mode)
            await store.load()
            lines.append(await update(store, name: repository.project.name))
        }
        return ProjectsReport(title: title(of: lines), lines: lines)
    }

    private static func update(_ store: UpdateStore, name: String) async -> ProjectsReport.Line {
        guard store.canUpdate else {
            let reason = store.operation.map { OperationText.sentence($0) } ?? store.error ?? "Nothing to update from"
            return ProjectsReport.Line(project: name, text: reason, outcome: .failed)
        }
        guard let report = await store.update() else {
            return ProjectsReport.Line(project: name, text: store.error ?? "Update failed", outcome: .failed)
        }
        if let stash = report.keptStash {
            return ProjectsReport.Line(project: name, text: report.title, outcome: .keptStash(stash))
        }
        return ProjectsReport.Line(
            project: name,
            text: report.title,
            outcome: report.showsCommits ? .changed : .unchanged
        )
    }

    /// `Updated 2 of 5 projects`, `Every project is up to date`, or `No project updated` when the rest failed.
    static func title(of lines: [ProjectsReport.Line]) -> String {
        let updated = lines.filter { $0.outcome != .unchanged && $0.outcome != .failed }.count
        if updated > 0 { return "Updated \(updated) of \(GitText.count(lines.count, "project"))" }
        return lines.contains { $0.outcome == .failed } ? "No project updated" : "Every project is up to date"
    }
}
