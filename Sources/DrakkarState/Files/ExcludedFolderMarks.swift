import DrakkarCore
import DrakkarModel
import Foundation

/// A project's own changes to the folders every project leaves out: the folders it marked and the lines it cancelled.
package struct ExcludedFolderMarks: Sendable, Hashable {
    /// Folders marked in the project's Files tree, as ``ExcludedFolders/mark(for:)`` writes them.
    package var excluded: [String]
    /// Lines of every project the project does not leave out, such as `/vendor`.
    package var included: [String]

    package init(excluded: [String] = [], included: [String] = []) {
        self.excluded = excluded
        self.included = included
    }

    /// True when the project leaves out exactly what every project does.
    package var isEmpty: Bool { excluded.isEmpty && included.isEmpty }
}

/// The marks of one project, as Settings › Files lists them under IN ONE PROJECT.
package struct ExcludedFolderProject: Sendable, Hashable, Identifiable {
    package var root: URL
    /// ``root`` as people read it, `~` for the home folder of its machine.
    package var shownRoot: String
    package var name: String
    package var marks: ExcludedFolderMarks

    package var id: String { PathKey.normalized(root) }
}

/// A change of a project's marks the user can take back: what the 3-second notice's Undo puts back.
package struct ExcludedFolderUndo: Sendable, Hashable {
    package var root: URL
    /// `Excluded docker/mysql/.db-data/ in primrose`, `Removed storage/app from primrose`.
    package var title: String
    package var before: ExcludedFolderMarks
    package var after: ExcludedFolderMarks
}

extension Preferences {
    /// The folders the project at `root` leaves out: every project's, as Settings keeps them, with the project's marks.
    package func excludedFolders(of root: URL) -> ExcludedFolders {
        let marks = excludedFolderMarks(of: root)
        return ExcludedFolders(
            settings: appSettings.settings.excludedFolders,
            marked: marks.excluded,
            cancelled: marks.included
        )
    }

    /// The project's own marks.
    package func excludedFolderMarks(of root: URL) -> ExcludedFolderMarks {
        // Read so that what shows the marks follows them: the preferences themselves are not observed.
        _ = revision
        let entry = preferences(for: root)
        return ExcludedFolderMarks(excluded: entry.excludedFolders, included: entry.includedFolders)
    }

    /// The projects with marks of their own, this Mac's first, in the order kept.
    package var excludedFolderProjects: [ExcludedFolderProject] {
        _ = revision
        let entries =
            self.entries.map { (entry: $0, host: nil as HostID?) }
            + placePreferences.flatMap { host, entries in entries.map { (entry: $0, host: host) } }
        var seen = Set<String>()
        return entries.compactMap { entry, host in
            let marks = ExcludedFolderMarks(excluded: entry.excludedFolders, included: entry.includedFolders)
            guard !marks.isEmpty, seen.insert(PathKey.normalized(entry.root)).inserted else { return nil }
            return ExcludedFolderProject(
                root: entry.root,
                shownRoot: delegate?.shownPath(entry.root, on: host) ?? entry.root.path(percentEncoded: false),
                name: projectName(at: entry.root),
                marks: marks
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Keeps the project's marks.
    package func setExcludedFolderMarks(_ marks: ExcludedFolderMarks, of root: URL) {
        var entry = preferences(for: root)
        entry.excludedFolders = marks.excluded
        entry.includedFolders = marks.included
        remember(entry)
    }

    /// Takes one mark of a project off in Settings › Files: a marked folder is no longer left out, a cancelled line
    /// is again; the notice in the Settings window has Undo.
    package func removeExcludedFolderMark(_ line: String, of root: URL) {
        let before = excludedFolderMarks(of: root)
        var after = before
        let key = ExcludedFolders.key(line)
        let wasCancelled = after.included.contains { ExcludedFolders.key($0) == key }
        after.excluded.removeAll { ExcludedFolders.key($0) == key }
        after.included.removeAll { ExcludedFolders.key($0) == key }
        guard after != before else { return }
        setExcludedFolderMarks(after, of: root)
        let name = projectName(at: root)
        let title = wasCancelled ? "Excluded \(line) in \(name) again" : "Removed \(line) from \(name)"
        noticeCenter.post(
            .excludedFolders(ExcludedFolderUndo(root: root, title: title, before: before, after: after)),
            category: nil,
            in: .settings
        )
    }

    /// Puts a project's marks back as they were before a change, unless they changed again since.
    package func undoExcludedFolders(_ undo: ExcludedFolderUndo) {
        guard excludedFolderMarks(of: undo.root) == undo.after else { return }
        setExcludedFolderMarks(undo.before, of: undo.root)
    }

    /// The name a project goes by in lists: its known name, else its folder's.
    private func projectName(at root: URL) -> String {
        let key = PathKey.normalized(root)
        return delegate?.knownProjects.all.first { PathKey.normalized($0.root) == key }?.name ?? root.lastPathComponent
    }
}

extension ProjectStore {
    /// The folders the project leaves out of its copies: every project's with its own marks.
    package var excludedFolders: ExcludedFolders {
        app?.preferencesApp.excludedFolders(of: project.root) ?? .standard
    }

    /// Leaves the folder out of this project, as Mark as excluded in the Files tree does.
    ///
    /// A line of every project the project cancelled for this folder is simply in force again.
    ///
    /// - Parameters:
    ///   - folder: The folder's path from the copy's root, ending with `/`.
    ///   - showsExcluded: The tree's eye: off, the folder leaves the tree and a notice with Undo says where it went.
    package func markExcluded(_ folder: String, showsExcluded: Bool) {
        guard let preferences = app?.preferencesApp else { return }
        let before = preferences.excludedFolderMarks(of: project.root)
        var after = before
        let cancelled = ExcludedFolders(patterns: before.included).patterns(leavingOutItself: folder)
        if cancelled.isEmpty {
            let line = ExcludedFolders.mark(for: folder)
            if !after.excluded.contains(where: { ExcludedFolders.key($0) == ExcludedFolders.key(line) }) {
                after.excluded.append(line)
            }
        } else {
            let keys = Set(cancelled.map(ExcludedFolders.key))
            after.included.removeAll { keys.contains(ExcludedFolders.key($0)) }
        }
        guard after != before else { return }
        preferences.setExcludedFolderMarks(after, of: project.root)
        guard !showsExcluded else { return }
        let title = "Excluded \(folder) in \(project.name)"
        let undo = ExcludedFolderUndo(root: project.root, title: title, before: before, after: after)
        post(.excludedFolders(undo), category: nil)
    }

    /// Takes the folder back into this project, as Cancel exclusion in the Files tree does: its own mark goes, a line
    /// of every project is cancelled for the project.
    ///
    /// - Parameters:
    ///   - folder: The folder's path from the copy's root, ending with `/`.
    ///   - roots: Where the copy's nested repositories start.
    package func cancelExclusion(_ folder: String, roots: [String]) {
        guard let preferences = app?.preferencesApp else { return }
        let before = preferences.excludedFolderMarks(of: project.root)
        var after = before
        let marked = Set(before.excluded.map(ExcludedFolders.key))
        for line in excludedFolders.patterns(leavingOutItself: folder, roots: roots) {
            let key = ExcludedFolders.key(line)
            if marked.contains(key) {
                after.excluded.removeAll { ExcludedFolders.key($0) == key }
            } else if !after.included.contains(where: { ExcludedFolders.key($0) == key }) {
                after.included.append(line)
            }
        }
        guard after != before else { return }
        preferences.setExcludedFolderMarks(after, of: project.root)
    }
}
