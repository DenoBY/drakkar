import DrakkarModel
import DrakkarServices
import Foundation

/// The Project view reads the disk one folder at a time, as folders open, like VS Code.
///
/// The root and every open folder whose parents are open are kept in sync with the disk; a closed
/// folder keeps what it showed and is read again when it opens.
extension FilesStore {
    /// Wait before a folder still being read shows Loading…: a quick read shows nothing.
    static let loadingDelay = Duration.milliseconds(150)

    /// The folders of `copy` Project shows: the root (`""`) and every open folder whose parents are open.
    func shownFolders(in copy: URL) -> Set<String> {
        let open = expanded[copy] ?? []
        var shown: Set<String> = [""]
        for folder in open where Self.parents(of: folder).allSatisfy(open.contains) {
            shown.insert(folder)
        }
        return shown
    }

    /// The folders above a path, outermost first: `a/b/c` → `a`, `a/b`.
    static func parents(of path: String) -> [String] {
        var parents: [String] = []
        var folder = ""
        for part in path.split(separator: "/").dropLast() {
            folder += (folder.isEmpty ? "" : "/") + part
            parents.append(folder)
        }
        return parents
    }

    /// Reads shown folders of `copy` that are inside `top` (or are `top`), as a folder opens.
    func readShown(under top: String, in copy: URL) {
        let folders = shownFolders(in: copy).filter { $0 == top || top.isEmpty || $0.hasPrefix(top + "/") }
        guard !folders.isEmpty else { return }
        Task { await readFolders(folders, in: copy) }
    }

    /// Reads folders of `copy` from disk together and shows them in one change of the tree.
    ///
    /// A folder never read before that takes longer than ``loadingDelay`` shows Loading…; a folder read
    /// again keeps its rows meanwhile. A folder asked for while it is being read is read once more after.
    func readFolders(_ folders: Set<String>, in copy: URL) async {
        let busy = readingFolders[copy] ?? []
        let later = folders.intersection(busy)
        if !later.isEmpty { pendingFolders[copy, default: []].formUnion(later) }
        let wanted = folders.subtracting(busy)
        guard !wanted.isEmpty else { return }
        readingFolders[copy, default: []].formUnion(wanted)
        let slow = Task { [weak self] in
            try? await Task.sleep(for: Self.loadingDelay)
            guard !Task.isCancelled, let self else { return }
            let unread = wanted.filter { self.listings[copy]?.contents[$0] == nil }
            if !unread.isEmpty { self.loadingFolders[copy, default: []].formUnion(unread) }
        }
        let results = await Self.read(wanted, in: copy, files: filesServices.files)
        slow.cancel()
        readingFolders[copy]?.subtract(wanted)
        if let loading = loadingFolders[copy], !loading.isDisjoint(with: wanted) {
            loadingFolders[copy] = loading.subtracting(wanted)
        }
        var listing = listings[copy] ?? Listing()
        for (folder, read) in results { listing.contents[folder] = read }
        if listings[copy] != listing { listings[copy] = listing }
        await openChains(Set(results.keys), in: copy)
        if let again = pendingFolders.removeValue(forKey: copy)?.intersection(shownFolders(in: copy)), !again.isEmpty {
            await readFolders(again, in: copy)
        }
    }

    @concurrent
    private nonisolated static func read(
        _ folders: Set<String>,
        in copy: URL,
        files: any ProjectFiles
    ) async -> [String: FolderRead] {
        // One folder after another, not in a task group: Swift 6.3's optimizer (release builds only)
        // made a group here, in this main-actor-by-default module, return no results, so the tree
        // stayed empty. A folder reads in well under a millisecond.
        var results: [String: FolderRead] = [:]
        for folder in folders {
            let url = folder.isEmpty ? copy : copy.appending(path: folder, directoryHint: .isDirectory)
            do {
                // The host lists a folder in its own order; the tree sorts as Finder does.
                let entries = try await files.entries(of: url)
                results[folder] = .entries(
                    entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                )
            } catch {
                results[folder] = .unreadable
            }
        }
        return results
    }

    /// An open folder that turns out to hold one folder only opens it too: the row shows both, `Sources/Drakkar`.
    private func openChains(_ folders: Set<String>, in copy: URL) async {
        guard let tree = tree(of: copy) else { return }
        var open = expanded[copy] ?? []
        var next: Set<String> = []
        for folder in folders where open.contains(folder) {
            guard let only = tree.onlyFolder(in: folder, showsExcluded: showsExcluded(in: copy)) else { continue }
            if open.insert(only).inserted { next.insert(only) }
        }
        guard !next.isEmpty else { return }
        expanded[copy] = open
        await readFolders(next, in: copy)
    }

    /// The folders a changed item touches, relative to the copy: its own folder, and itself when it is one.
    ///
    /// An item that came, went or was renamed touches the folder above its own too: that folder's read
    /// tells whether its own folder holds anything, and an empty folder has no row.
    nonisolated static func changedFolders(at relative: String, isDirectory: Bool, namesChange: Bool) -> Set<String> {
        let parent = (relative as NSString).deletingLastPathComponent
        var folders: Set<String> = [parent]
        if isDirectory, !relative.isEmpty { folders.insert(relative) }
        if namesChange, !parent.isEmpty { folders.insert((parent as NSString).deletingLastPathComponent) }
        return folders
    }
}

/// Which folders of a copy a batch of changes on disk touched.
package enum FolderChange: Sendable, Hashable {
    /// Events were dropped: every shown folder is read again.
    case all
    /// Folders relative to the copy, `""` for its root.
    case folders(Set<String>)

    /// Both changes together.
    func merged(with other: Self?) -> Self {
        switch (self, other) {
        case (.folders(let mine), .folders(let theirs)?): .folders(mine.union(theirs))
        case (.folders, nil): self
        default: .all
        }
    }
}
