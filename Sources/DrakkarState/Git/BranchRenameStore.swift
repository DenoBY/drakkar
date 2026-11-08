import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// Rename branch…: a new name for a local branch, here and, for a branch on origin, there too.
@Observable
package final class BranchRenameStore {
    /// The Git log whose branch is renamed; it carries out the rename.
    package let log: GitLogStore
    /// The local branch.
    package let key: BranchKey
    /// The branch's name now: `feature/a`.
    package let branch: String
    /// The typed name, ``branch`` at first; the form writes it back as the user types.
    package var name: String {
        didSet { scheduleCheck() }
    }
    /// Rename on origin too; it counts only while ``offersOrigin``.
    package var renamesOnOrigin = true {
        didSet { scheduleCheck() }
    }
    /// The branch on origin Rename on origin too renames, its short name there; `nil` without one, and then the
    /// form has no box.
    ///
    /// Of a workspace of several repositories, the first project's that has one.
    package private(set) var originBranch: String?
    /// The branch's upstream, `origin/feature/a`; `nil` without one.
    package private(set) var upstream: String?
    /// The upstream when it is origin's main branch, `origin/main`, which Rename never renames on origin; `nil`
    /// otherwise.
    ///
    /// Of a workspace of several repositories, the first project's, as ``upstream``.
    package private(set) var keptMain: String?
    /// The workspace that has the branch checked out, which keeps its own name; `nil` for the main checkout and
    /// a branch checked out nowhere.
    package private(set) var workspaceName: String?
    /// True once ``load()`` read what origin has.
    package private(set) var isLoaded = false
    package private(set) var isRenaming = false
    /// Why git refused, shown under the form.
    package private(set) var error: String?
    /// What git printed when it refused, when it printed more than one line.
    package private(set) var errorOutput: [String] = []

    /// A check of the name, with the name and box it was made for.
    private struct NameCheck {
        var name: String
        var onOrigin: Bool
        var result: PushNameCheck
    }

    /// The last check of the name.
    private var checked: NameCheck?
    @ObservationIgnored private var target: BranchRenameTarget?
    @ObservationIgnored private var facts: [BranchOriginFacts] = []
    @ObservationIgnored private var checking: Task<Void, Never>?

    /// How long typing pauses before the name is checked; git is asked each time.
    static let checkDelay: Duration = .milliseconds(250)

    /// Creates the form's model; ``load()`` reads what origin has.
    ///
    /// - Parameters:
    ///   - log: The window's Git log.
    ///   - key: The local branch, `refs/heads/…`.
    package init(log: GitLogStore, key: BranchKey) {
        self.log = log
        self.key = key
        branch = GitLogStore.localName(of: key.ref) ?? key.ref
        name = branch
    }

    /// True when the form shows Rename on origin too.
    package var offersOrigin: Bool {
        originBranch != nil
    }

    /// The typed name without the spaces around it.
    package var newName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True while the name is the branch's own: Rename is off, with nothing to say.
    package var isUnchanged: Bool {
        newName == branch
    }

    /// The check of the name as typed with the box as set; `nil` until it is made, and for an empty or unchanged
    /// name.
    package var check: PushNameCheck? {
        guard let checked, checked.name == newName, checked.onOrigin == checksOrigin else { return nil }
        return checked.result
    }

    /// Why the name cannot be used: `Type a name for the branch.`, or the check's sentence; `nil` while it can or
    /// is unchanged.
    package var problem: String? {
        if newName.isEmpty { return "Type a name for the branch." }
        return isUnchanged ? nil : check?.problem(for: newName)
    }

    /// Why the branch must not be renamed now; it follows the agents' status while the form is open.
    package var refusal: BranchRenameRefusal? {
        log.renameRefusal(of: key)
    }

    /// True when Rename can run: a name whose check has not come yet counts, as Rename checks it first.
    package var canRename: Bool {
        isLoaded && !isRenaming && !newName.isEmpty && !isUnchanged && (check ?? .free) == .free && refusal == nil
    }

    /// Reads where the branch is checked out and what origin has of it, then checks the name.
    package func load() async {
        guard let target = log.renameTarget(of: branch, in: key.project) else {
            error = "The branch is gone."
            return
        }
        do {
            facts = try await log.originFacts(of: target)
        } catch {
            facts = []
            gitLog.error("Origin of a branch to rename unread: \(error.message, privacy: .private)")
        }
        self.target = target
        workspaceName =
            switch target.holder {
            case .copy(let copy): copy.name
            case .group(_, let workspace): workspace.name
            case .nowhere, .main: nil
            }
        originBranch = facts.lazy.compactMap(\.branch).first
        upstream = facts.first?.tracking.map { Self.shortName(of: $0) }
        keptMain = facts.first?.keptMain
        isLoaded = true
        await recheck()
    }

    /// Checks the name as typed now, here and, with the box on, on origin.
    package func recheck() async {
        let name = newName
        let onOrigin = checksOrigin
        guard let target, !name.isEmpty, name != branch else { return }
        let result = await log.checkName(name, of: target, facts: facts, onOrigin: onOrigin)
        // Re-check after await: the name or box may have changed meanwhile. A check of the same name and box,
        // even one that overlapped another, is kept: dropping it left no check until the other came back.
        guard name == newName, onOrigin == checksOrigin else { return }
        checked = NameCheck(name: name, onOrigin: onOrigin, result: result)
    }

    /// Renames the branch; with the box on, on origin too.
    ///
    /// - Returns: What happened, for the notice; `nil` when nothing was renamed and ``error`` or ``problem`` says
    ///   why.
    package func rename() async -> BranchRenameResult? {
        guard canRename else { return nil }
        isRenaming = true
        error = nil
        errorOutput = []
        defer { isRenaming = false }
        if check == nil {
            // ↵ right after typing comes before the check: Rename makes it, and a taken name stops it there.
            checking?.cancel()
            await recheck()
            guard check == .free else { return nil }
        }
        do {
            return try await log.renameBranch(key, to: newName, onOrigin: checksOrigin)
        } catch {
            self.error = error.message
            errorOutput = error.output
            return nil
        }
    }

    /// True when the name is checked on origin too: the box is shown and on.
    private var checksOrigin: Bool {
        offersOrigin && renamesOnOrigin
    }

    private func scheduleCheck() {
        checking?.cancel()
        checking = Task { [weak self] in
            try? await Task.sleep(for: Self.checkDelay)
            guard !Task.isCancelled else { return }
            await self?.recheck()
        }
    }

    /// `origin/feature/a` for an upstream on origin, `feature/a` for a local one.
    private static func shortName(of tracking: BranchTracking) -> String {
        let prefix = "refs/heads/"
        let branch = tracking.merge.hasPrefix(prefix) ? String(tracking.merge.dropFirst(prefix.count)) : tracking.merge
        return tracking.remote == "." ? branch : "\(tracking.remote)/\(branch)"
    }
}
