import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// What the New branch form says about the typed name.
package struct BranchNameCheck: Sendable, Hashable {
    /// How the message is coloured and whether Create works.
    package enum Tone: Sendable, Hashable {
        case fine
        /// Create works, but the name is unusual.
        case warning
        /// Create is off.
        case error
    }

    package var tone: Tone
    package var message: String

    /// What a plain branch is for, shown under a usable name.
    static let plainBranch = "Plain branch in your main checkout. For an agent, use New workspace."

    /// Checks `name` the way `git check-ref-format --branch` does, against existing branches and
    /// the workspaces' branch prefix.
    ///
    /// - Parameters:
    ///   - name: The typed name, trimmed.
    ///   - existing: Local branch names.
    ///   - workspacePrefix: Prefix of workspace branches, `worktree-` by default.
    /// - Returns: The tone and the sentence under the field.
    package static func check(_ name: String, existing: Set<String>, workspacePrefix: String) -> BranchNameCheck {
        if name.isEmpty { return BranchNameCheck(tone: .fine, message: plainBranch) }
        if !isValid(name) {
            return BranchNameCheck(tone: .error, message: "Not a valid branch name: no spaces, ~ ^ : ? * [ \\ or “..”.")
        }
        if existing.contains(name) { return BranchNameCheck(tone: .error, message: "Branch \(name) already exists.") }
        if !workspacePrefix.isEmpty, name.hasPrefix(workspacePrefix) {
            return BranchNameCheck(
                tone: .warning,
                message:
                    "\(workspacePrefix)* names belong to workspaces. This one is a plain branch here, with no workspace."
            )
        }
        return BranchNameCheck(tone: .fine, message: plainBranch)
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

/// New branch… ⌥⌘N: a plain branch in the main checkout.
@Observable
package final class NewBranchStore {
    package let project: ProjectStore
    /// The typed name; the form writes it back as the user types.
    package var name = "" {
        didSet { recheck() }
    }
    /// Revisions to start from: the current branch first.
    package private(set) var bases: [BranchBase] = []
    package var base: BranchBase?
    package var checkout = true
    package private(set) var check = BranchNameCheck(tone: .fine, message: BranchNameCheck.plainBranch)
    package private(set) var isCreating = false
    /// Why git refused, shown under the form.
    package private(set) var error: String?

    @ObservationIgnored private var existing: Set<String> = []

    /// Creates the form's model; ``load()`` lists the bases.
    ///
    /// - Parameters:
    ///   - project: The project whose main checkout gets the branch.
    ///   - base: Revision to start from instead of the current branch, such as a branch row's.
    package init(project: ProjectStore, base: String? = nil) {
        self.project = project
        requestedBase = base
    }

    @ObservationIgnored private let requestedBase: String?

    /// True when Create can run.
    package var canCreate: Bool {
        !isCreating && !name.isEmpty && check.tone != .error
    }

    /// Reads the branches and tags to start from.
    package func load() async {
        let refs = await project.branchRefs()
        existing = Set(refs.filter { $0.kind == .local }.map(\.name))
        bases = Self.bases(from: refs, current: project.main.branch)
        base = bases.first { $0.name == requestedBase } ?? bases.first
        recheck()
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
        let prefix = project.app?.settings.branchPrefix ?? WorktreeLayout().branchPrefix
        check = BranchNameCheck.check(name, existing: existing, workspacePrefix: prefix)
    }

    /// Creates the branch and switches to it when ``checkout`` is on.
    ///
    /// - Returns: The notice to show, `nil` when git refused and ``error`` says why.
    package func create() async -> GitActionReport? {
        guard canCreate else { return nil }
        isCreating = true
        error = nil
        let start = base.flatMap { $0.kind == .current ? nil : $0.name }
        do {
            try await project.services.git.createBranch(
                name,
                at: start,
                checkout: checkout,
                in: project.project.root
            )
        } catch {
            self.error = ProjectStore.message(of: error)
            isCreating = false
            return nil
        }
        await project.refreshGit()
        isCreating = false
        return GitActionReport(
            title: "Created branch \(name)",
            detail: (checkout ? "Checked out · from " : "From ") + (base?.name ?? "HEAD")
        )
    }
}
