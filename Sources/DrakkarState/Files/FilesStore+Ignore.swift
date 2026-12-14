import DrakkarModel
import Foundation

/// What Add to .gitignore and Add to .git/info/exclude in Git › of a tree row can do.
package enum TreeIgnore: Sendable, Hashable {
    /// Nothing ignores the path, and git does not track all of it.
    case available
    /// git tracks the file, or every file of the folder with none new: a pattern would not hide it.
    case tracked
    /// git ignores it already, by its own pattern or a folder's above it.
    case ignored
}

/// Git › Add to .gitignore and Add to .git/info/exclude wrote their line: `Added to .gitignore`, under it the
/// branch and the line.
package struct IgnoreAddedNotice: Sendable, Hashable {
    package var file: IgnoreFile
    /// The branch of the copy, or its name when it has none.
    package var branch: String
    /// The line written: `/scratch.py`, `/notes/`.
    package var line: String

    /// `Added to .git/info/exclude`.
    package var title: String {
        "Added to \(file.name)"
    }
}

extension FilesStore {
    /// What Add to .gitignore and Add to .git/info/exclude of the file or folder `path` of the shown copy find;
    /// `nil` outside git, where Git › is not offered.
    package func ignore(of path: String, isFolder: Bool) -> TreeIgnore? {
        guard isInRepository(path, in: copyPath), let listing = listings[copyPath] else { return nil }
        return Self.ignore(
            of: path,
            isFolder: isFolder,
            marks: listing.marks,
            files: listing.files,
            ignored: tree(of: copyPath)?.ignored ?? IgnoredPaths(listing.ignored)
        )
    }

    /// What adding `path` to an ignore file finds among git's lists of the copy: its `marks`, the `files` it lists
    /// (tracked and new) and the `ignored` paths.
    ///
    /// A file is tracked unless git calls it new; a folder only while it holds a listed file and no new one. A
    /// path git does not list at all is left to the host to judge.
    static func ignore(
        of path: String,
        isFolder: Bool,
        marks: [String: GitMark],
        files: [String],
        ignored: IgnoredPaths
    ) -> TreeIgnore {
        if ignored.contains(path) { return .ignored }
        guard isFolder else {
            if marks[path] == .untracked { return .available }
            return files.contains(path) ? .tracked : .available
        }
        if marks.contains(where: { PathKey.isStrictlyInside($0.key, path) && $0.value == .untracked }) {
            return .available
        }
        return files.contains { PathKey.isStrictlyInside($0, path) } ? .tracked : .available
    }

    /// The line Add to .gitignore and Add to .git/info/exclude write for `path` of the shown copy: by path from its
    /// repository's root, `/scratch.py`, `/notes/`; `nil` outside git and for a name with a line break.
    package func ignoreLine(of path: String, isFolder: Bool) -> String? {
        place(of: path, in: copyPath).flatMap { IgnoreLine.exact($0.path, isFolder: isFolder) }
    }

    /// The rule git ignores `path` of the shown copy by, which the greyed Adds name; `nil` when none does, or git
    /// could not say.
    package func ignoreRule(of path: String) async -> IgnoreRule? {
        guard let place = place(of: path, in: copyPath) else { return nil }
        return try? await services.git.ignoreRule(of: place.path, in: place.repository.folder)
    }

    /// Add to .gitignore and Add to .git/info/exclude: writes the line that ignores the file or folder `path` of the
    /// shown copy, says so in a notice, and lists the copy again so its row takes the ignored colour.
    ///
    /// `.gitignore` is the one at the root of the path's repository; `info/exclude` is shared by the project and all
    /// its workspaces, whose trees are listed again too. A path git tracks or ignores already is refused, with why.
    package func addToIgnore(_ path: String, isFolder: Bool, file: IgnoreFile) async {
        let copy = copyPath
        guard let place = place(of: path, in: copy) else { return }
        let outcome: IgnoreOutcome
        do {
            outcome = try await services.git.ignore(
                place.path,
                isFolder: isFolder,
                in: file,
                repository: place.repository.folder
            )
        } catch {
            fail("Could not add to \(file.name)", error)
            return
        }
        // Re-check after await: the project may have closed meanwhile.
        guard let project else { return }
        let title = "Not added to \(file.name)"
        switch outcome {
        case .added(let line, _):
            let branch = project.workspace(at: copy)?.branch ?? name(of: copy)
            project.notice = .ignoreAdded(IgnoreAddedNotice(file: file, branch: branch, line: line))
        case .tracked:
            project.notice = .failure(title: title, detail: IgnoreWords.tracked)
        case .ignored(let rule):
            project.notice = .failure(title: title, detail: IgnoreWords.ignored(by: rule))
        case .failed(let target, let reason):
            project.notice = .failure(
                title: "Could not add to \(file.name)",
                detail: "\(target.path(percentEncoded: false)): \(reason)"
            )
            return
        }
        // A new `.gitignore` shows in its repository's root folder; `info/exclude` changes no folder of a copy.
        await refresh(copy, change: .folders([String(place.repository.prefix.dropLast())]))
        guard file == .exclude else { return }
        for other in listings.keys where other != copy {
            await refresh(other, change: .folders([]))
        }
    }
}

/// The words of Git › in the tree's menu: why its Adds are off.
package enum IgnoreWords {
    /// Why the Adds are off on a path git tracks.
    package static let tracked = "Tracked by git: ignoring it won't hide it."

    /// Why the Adds are off on a path git ignores: `Already ignored by .git/info/exclude`.
    package static func ignored(by rule: IgnoreRule?) -> String {
        "Already ignored by \(rule?.source ?? "git")"
    }
}
