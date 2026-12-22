import DrakkarModel
import DrakkarServices
import Foundation

extension HostDeletes {
    /// How many files open in the editor in the copies at the normalized paths `keys` have edits not on disk, beyond
    /// the `agreed` ones a removal's dialog listed: a removal would lose them.
    func unsavedCount(at keys: Set<String>, agreed: Set<UUID>) -> Int {
        appWindows.allStores.flatMap { $0.tabState.unsavedFiles(at: keys) }.filter { !agreed.contains($0.id) }.count
    }

    /// Opens again the tabs the removal `batch` closed in those of `folders` that are on disk.
    ///
    /// The removal stopped before them, or Undo brought them back. Those of the others go, unless the batch's Undo
    /// brings them back.
    func restoreRetiredTabs(batch: UUID, in folders: [URL]) async {
        for store in retiredTabStores {
            var asked: Set<String> = []
            var present: Set<String> = []
            // Each store asks its own machine: a server's place has its folders there.
            for folder in folders where store.tabState.hasRetired(of: batch, in: folder) {
                asked.insert(PathKey.normalized(folder))
                if await store.services.files.isFolder(folder) == true { present.insert(PathKey.normalized(folder)) }
            }
            // Re-check after await: another restore may have opened them meanwhile, which took them, or the project
            // may have closed.
            guard !store.isClosed else { continue }
            present = present.filter { !isTakenByLaterRemoval($0, than: batch, in: store) }
            store.tabState.restoreRetiredTabs(batch: batch, at: present)
            store.tabState.forgetLostRetired(of: batch, in: asked.subtracting(present)) {
                workspaceTrash.trash.bringsBack($0, of: batch)
            }
        }
    }

    // A tab opened in a folder a later Delete takes outlives the folder and keeps its row, as when that Delete started
    // while the Undo of `batch` still ran.
    private func isTakenByLaterRemoval(_ key: String, than batch: UUID, in store: ProjectStore) -> Bool {
        store.removals.removesFolder(around: key) || workspaceTrash.trash.keepsWorkspace(at: key, after: batch)
    }

    /// Forgets the tabs the removal `batch` closed: its Undo is over.
    func forgetRetiredTabs(of batch: UUID) {
        for store in retiredTabStores { store.tabState.forgetRetired(of: batch) }
    }

    /// The stores whose tabs a removal closes, each once: those of this Mac's projects and of the servers' places.
    private var retiredTabStores: [ProjectStore] {
        var seen: Set<ObjectIdentifier> = []
        return (appWindows.allStores + placeStores).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }
}
