import Foundation

/// Ignored folders: git lists `vendor/` as one entry, so the tree reads its contents from disk
/// one level at a time, while the folder is open.
extension FilesStore {
    /// Wait before an ignored folder still being read shows Loading…: a quick read shows nothing.
    static let loadingDelay = Duration.milliseconds(150)

    /// Open folders of `copy` in All that are ignored or inside an ignored folder, without the trailing `/`.
    func openIgnoredFolders(in copy: URL) -> Set<String> {
        guard let listing = listings[copy], let open = expanded[copy], !open.isEmpty else { return [] }
        let roots = listing.ignored.filter { $0.hasSuffix("/") }.map { String($0.dropLast()) }
        guard !roots.isEmpty else { return [] }
        return open.filter { path in roots.contains { path == $0 || path.hasPrefix($0 + "/") } }
    }

    /// Reads the open ignored folders of `copy` that were not read yet, off the main actor.
    func readIgnoredFolders(in copy: URL) {
        let contents = listings[copy]?.ignoredContents ?? [:]
        for folder in openIgnoredFolders(in: copy) where contents[folder] == nil {
            Task { await readIgnored(folder, in: copy) }
        }
    }

    /// Reads every open ignored folder of `copy` again after a change on disk.
    ///
    /// Contents of closed folders are dropped: opening one again reads it fresh.
    func rereadIgnoredFolders(in copy: URL) async {
        let open = openIgnoredFolders(in: copy)
        if let contents = listings[copy]?.ignoredContents, contents.keys.contains(where: { !open.contains($0) }) {
            listings[copy]?.ignoredContents = contents.filter { open.contains($0.key) }
        }
        await withTaskGroup { group in
            for folder in open {
                group.addTask { await self.readIgnored(folder, in: copy) }
            }
        }
    }

    /// Reads one ignored folder; a folder that cannot be read counts as empty.
    func readIgnored(_ folder: String, in copy: URL) async {
        guard readingFolders[copy, default: []].insert(folder).inserted else { return }
        let slow = Task { [weak self] in
            try? await Task.sleep(for: Self.loadingDelay)
            guard !Task.isCancelled, let self, self.listings[copy]?.ignoredContents[folder] == nil else { return }
            self.loadingFolders[copy, default: []].insert(folder)
        }
        let url = copy.appending(path: folder, directoryHint: .isDirectory)
        let entries = (try? await filesServices.files.entries(of: url)) ?? []
        slow.cancel()
        readingFolders[copy]?.remove(folder)
        if loadingFolders[copy]?.contains(folder) == true { loadingFolders[copy]?.remove(folder) }
        // Re-check after await: the folder may have been closed while it was read.
        guard openIgnoredFolders(in: copy).contains(folder) else { return }
        if listings[copy]?.ignoredContents[folder] != entries { listings[copy]?.ignoredContents[folder] = entries }
    }
}
