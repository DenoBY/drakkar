import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the New branch form says about the typed name.
package struct BranchNameCheck: Sendable, Hashable {
    /// How the message is coloured and whether Create works.
    package enum Tone: Sendable, Hashable {
        case fine
        /// Create is off.
        case error
    }

    package var tone: Tone
    package var message: String

    /// What a plain branch is for, shown under a usable name.
    static let plainBranch = "Plain branch in your main checkout. For an agent, use New workspace."
    /// What a branch made in every project of a folder of several is for.
    static let plainBranches = "Plain branch in the main checkout of every project. For an agent, use New workspace."

    /// Checks `name` the way `git check-ref-format --branch` does and against existing branches.
    ///
    /// No prefix is reserved: base lists tell busy branches by where they are checked out.
    ///
    /// - Parameters:
    ///   - name: The typed name, trimmed.
    ///   - existing: Local branch names.
    ///   - fine: The sentence under a usable name.
    /// - Returns: The tone and the sentence under the field.
    package static func check(_ name: String, existing: Set<String>, fine: String = plainBranch) -> BranchNameCheck {
        if name.isEmpty { return BranchNameCheck(tone: .fine, message: fine) }
        if !isValid(name) {
            return BranchNameCheck(tone: .error, message: "Not a valid branch name: no spaces, ~ ^ : ? * [ \\ or “..”.")
        }
        if existing.contains(name) { return BranchNameCheck(tone: .error, message: "Branch \(name) already exists.") }
        return BranchNameCheck(tone: .fine, message: fine)
    }

    /// The rules of `git check-ref-format` for a branch name.
    static func isValid(_ name: String) -> Bool {
        let forbidden: Set<Character> = [" ", "~", "^", ":", "?", "*", "[", "\\"]
        if name == "@" || name.hasPrefix("-") || name.hasPrefix("/") || name.hasSuffix("/") || name.hasSuffix(".") {
            return false
        }
        if name.contains("..") || name.contains("@{") || name.contains("//") { return false }
        if name.contains(where: {
            forbidden.contains($0) || $0.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        }) {
            return false
        }
        return !name.split(separator: "/").contains { $0.hasPrefix(".") || $0.hasSuffix(".lock") }
    }
}

/// A revision a new branch can start from.
package struct BranchBase: Sendable, Hashable, Identifiable {
    /// Where the revision comes from, shown as its note in the From list.
    package enum Kind: Sendable, Hashable {
        /// The branch checked out in the main checkout, or HEAD when detached.
        case current
        /// Another local branch.
        case local
        /// A remote branch, the current branch's upstream first.
        case remote
        /// A tag.
        case tag
    }

    package var id: String { name }
    package var name: String
    package var kind: Kind
}

/// New branch… ⌥⌘N: a plain branch in the main checkout; New branch in all projects… makes it in every
/// repository of a folder of several.
@Observable
package final class NewBranchStore {
    /// The project whose window shows the form; weak, so a closed project is freed while the form is still kept.
    package private(set) weak var project: ProjectStore?
    /// The projects that get the branch, each in its main checkout: ``project`` alone, or every repository
    /// of a folder of several; those still open.
    package var projects: [ProjectStore] {
        held.compactMap(\.store)
    }
    /// True for New branch in all projects….
    package let isForAllProjects: Bool
    /// The typed name; the form writes it back as the user types.
    package var name = "" {
        didSet { recheck() }
    }
    /// Revisions to start from: the current branch first; for all projects, then those every project has.
    package private(set) var bases: [BranchBase] = []
    package var base: BranchBase?
    package var checkout = true
    package private(set) var check = BranchNameCheck(tone: .fine, message: BranchNameCheck.plainBranch)
    package private(set) var isCreating = false
    /// Why git refused, shown under the form.
    package private(set) var error: String?
    /// What git printed when it refused, when it printed more than one line.
    package private(set) var errorOutput: [String] = []

    /// Local branch names, each with the repository name of the first of ``projects`` that has it.
    @ObservationIgnored private var existing: [String: String?] = [:]
    @ObservationIgnored private let held: [HeldProject]

    /// A project of ``projects``, held weakly as ``project`` is.
    private struct HeldProject {
        weak var store: ProjectStore?
    }

    /// Creates the form's model; ``load()`` lists the bases.
    ///
    /// - Parameters:
    ///   - project: The project whose main checkout gets the branch.
    ///   - base: Revision to start from instead of the current branch, such as a branch row's.
    package init(project: ProjectStore, base: String? = nil) {
        self.project = project
        held = [HeldProject(store: project)]
        isForAllProjects = false
        requestedBase = base
    }

    /// Creates the model of New branch in all projects…: one branch, by one name, in every repository of the
    /// folder of several `root`.
    package init(allProjectsOf root: ProjectStore) {
        project = root
        held = root.rootRepositories.map { HeldProject(store: $0.store) }
        isForAllProjects = true
        requestedBase = nil
        check = BranchNameCheck(tone: .fine, message: BranchNameCheck.plainBranches)
    }

    @ObservationIgnored private let requestedBase: String?

    /// True when Create can run.
    package var canCreate: Bool {
        !isCreating && !name.isEmpty && check.tone != .error && !projects.isEmpty
    }

    /// Reads the branches and tags to start from.
    package func load() async {
        var lists: [[BranchBase]] = []
        var existing: [String: String?] = [:]
        for store in projects {
            let refs = await store.branchRefs()
            for ref in refs where ref.kind == .local && existing[ref.name] == nil {
                existing.updateValue(store.repositoryName, forKey: ref.name)
            }
            lists.append(Self.bases(from: refs, current: store.main.branch))
        }
        self.existing = existing
        if isForAllProjects {
            bases = Self.commonBases(lists, current: project?.branchSummary ?? "HEAD")
        } else {
            bases = lists.first ?? []
        }
        base = bases.first { $0.name == requestedBase } ?? bases.first
        recheck()
    }

    /// The bases of several projects: each one's current branch first, as one row named `current`, then the
    /// revisions every project has by name, in the first project's order.
    static func commonBases(_ lists: [[BranchBase]], current: String) -> [BranchBase] {
        let names = lists.map { Set($0.map(\.name)) }
        var result = [BranchBase(name: current, kind: .current)]
        for base in lists.first ?? [] where base.kind != .current && names.allSatisfy({ $0.contains(base.name) }) {
            result.append(base)
        }
        return result
    }

    /// The current branch, its upstream, other local branches, remote branches, then tags.
    package static func bases(from refs: [BranchRef], current: String?) -> [BranchBase] {
        var result: [BranchBase] = [BranchBase(name: current ?? "HEAD", kind: .current)]
        let upstream = refs.first { $0.isCurrent && $0.kind == .local }?.upstream
        if let upstream { result.append(BranchBase(name: upstream, kind: .remote)) }
        for ref in refs where ref.kind == .local && ref.name != current {
            result.append(BranchBase(name: ref.name, kind: .local))
        }
        for ref in refs where ref.kind == .remote && ref.name != upstream {
            result.append(BranchBase(name: ref.name, kind: .remote))
        }
        for ref in refs where ref.kind == .tag {
            result.append(BranchBase(name: ref.name, kind: .tag))
        }
        return result
    }

    private func recheck() {
        let fine = isForAllProjects ? BranchNameCheck.plainBranches : BranchNameCheck.plainBranch
        check = BranchNameCheck.check(name, existing: Set(existing.keys), fine: fine)
        // One project of several having it already is named: the others do not.
        if isForAllProjects, check.tone == .error, let holder = existing[name] ?? nil {
            check.message = "Branch \(name) already exists in \(holder)."
        }
    }

    /// Creates the branch and switches to it when ``checkout`` is on.
    ///
    /// For all projects it goes on past a project git refuses: the branch stays in those that made it.
    ///
    /// - Returns: The notice to show, `nil` when git refused in every project and ``error`` says why.
    package func create() async -> GitActionReport? {
        guard canCreate else { return nil }
        isCreating = true
        error = nil
        errorOutput = []
        guard isForAllProjects else {
            defer { isCreating = false }
            guard let project, await create(in: project) else { return nil }
            return GitActionReport(
                title: "Created branch \(name)",
                detail: (checkout ? "Checked out · from " : "From ") + (base?.name ?? "HEAD")
            )
        }
        var failed: [String] = []
        let projects = projects
        for store in projects {
            guard !(await create(in: store)) else { continue }
            failed.append("\(store.repositoryName ?? store.project.name): \(error ?? "git refused")")
        }
        isCreating = false
        let made = projects.count - failed.count
        guard made > 0 else {
            error = failed.joined(separator: "\n")
            errorOutput = []
            return nil
        }
        error = nil
        errorOutput = []
        let from = (checkout ? "Checked out · from " : "From ") + (base?.name ?? "HEAD")
        return GitActionReport(
            title: "Created branch \(name) in \(made) of \(GitText.count(projects.count, "project"))",
            detail: failed.isEmpty ? from : "Not in " + failed.joined(separator: "; ")
        )
    }

    /// Creates the branch in the main checkout of `store`.
    ///
    /// - Returns: False when git refused; ``error`` says why.
    private func create(in store: ProjectStore) async -> Bool {
        let start = base.flatMap { $0.kind == .current ? nil : $0.name }
        do {
            try await store.services.git.createBranch(name, at: start, checkout: checkout, in: store.project.root)
        } catch {
            await showFailure(error, in: store)
            return false
        }
        await store.refreshGit()
        return true
    }

    /// Says what failed: git's own line, or for a long output the command, and whether the branch came to be.
    private func showFailure(_ failure: any Error, in store: ProjectStore) async {
        guard let long = ProjectStore.longFailure(of: failure) else {
            error = ErrorText.of(failure)
            return
        }
        let name = name
        let command = checkout ? "git switch -c \(name)" : "git branch \(name)"
        var summary = "\(command) exited with \(long.status)."
        // `git switch -c` makes no branch when the switch itself fails: one left behind means its hook failed.
        let root = store.project.root
        if checkout, (try? await store.services.git.branchExists(name, in: root)) == true {
            summary += " The branch is created; the checkout hook failed."
            await store.refreshGit()
        }
        error = summary
        errorOutput = long.lines
    }
}
