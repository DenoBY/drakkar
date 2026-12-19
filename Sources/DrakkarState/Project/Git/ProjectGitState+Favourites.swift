import DrakkarModel
import Foundation

extension ProjectGitState {
    /// The remote whose default branch starts as a favourite.
    static let favouritesRemote = "origin"

    /// The refs that are favourites until the user unstars them: the default branch and `origin/<default>`.
    private var favouriteDefaults: Set<String> {
        BranchFavourites.defaults(defaultBranch: defaultBranch, remote: Self.favouritesRemote)
    }

    /// True when `ref` carries a star in the branch menu and the Git log tree.
    package func isFavourite(_ ref: BranchRef) -> Bool {
        ref.kind != .tag && branchFavourites.contains(ref.fullName, defaults: favouriteDefaults)
    }

    /// Splits `refs` into the favourites, the default branch first, and the rest, each in the given order.
    package func favouritesFirst(_ refs: [BranchRef]) -> (favourites: [BranchRef], others: [BranchRef]) {
        branchFavourites.split(refs.filter { $0.kind != .tag }, defaults: favouriteDefaults)
    }

    /// Puts the star on `ref`, or takes it off (Add to / Remove from favourites).
    package func toggleFavourite(_ ref: BranchRef) {
        guard ref.kind != .tag else { return }
        branchFavourites.toggle(ref.fullName, defaults: favouriteDefaults)
        saveBranchFavourites()
    }

    /// Puts the star back on the ref named `fullName`, as Undo of a deletion does; one that has it keeps it.
    func restoreFavourite(_ fullName: String) {
        guard !branchFavourites.contains(fullName, defaults: favouriteDefaults) else { return }
        branchFavourites.toggle(fullName, defaults: favouriteDefaults)
        saveBranchFavourites()
    }

    /// Moves the star of the ref named `old` to the ref named `new`, as a rename does; a ref without one moves
    /// none.
    func moveFavourite(from old: String, to new: String) {
        let defaults = favouriteDefaults
        guard branchFavourites.contains(old, defaults: defaults) else { return }
        var favourites = branchFavourites
        favourites.starred.remove(old)
        if !favourites.contains(new, defaults: defaults) { favourites.toggle(new, defaults: defaults) }
        branchFavourites = favourites
        saveBranchFavourites()
    }

    /// Reads the default branch (`origin/HEAD`, else `main` or `master`), for the stars it starts with.
    ///
    /// Callers start it alongside reading the refs, so the menu waits for one process, not two.
    func refreshDefaultBranch() async {
        guard let services = delegate?.services else { return }
        do {
            let head = try await services.git.defaultBranch(remote: Self.favouritesRemote, in: root)
            if head != defaultBranch { defaultBranch = head }
        } catch {
            // The stars keep the default branch last read; main and master stand in before the first read.
            Self.log.error("Reading origin's default branch failed", error: error)
        }
    }

    /// Drops the stars of branches gone from `refs`.
    ///
    /// Synchronous on purpose: called right after the refs are read and checked as current, a star
    /// put on a newer branch meanwhile cannot be dropped by an older list.
    ///
    /// - Parameter refs: Every branch and tag as just read.
    func pruneFavourites(keeping refs: [BranchRef]) {
        var favourites = branchFavourites
        guard favourites.prune(keeping: refs) else { return }
        branchFavourites = favourites
        saveBranchFavourites()
    }

    private func saveBranchFavourites() {
        let starred = branchFavourites.starred.sorted()
        let unstarred = branchFavourites.unstarred.sorted()
        delegate?.updatePreferences {
            $0.favouriteBranches = starred
            $0.unstarredBranches = unstarred
        }
    }
}
