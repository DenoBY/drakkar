import DrakkarModel
import Foundation
import Observation

/// A branch or tag of the Branch popover.
package struct LogBranchChoice: Sendable, Equatable {
    package var ref: BranchRef
    /// What a press puts in the Branch filter.
    package var branch: LogBranch
    package var isFavourite: Bool
    package var isOn: Bool
}

/// The branches and tags of the Branch popover under one heading: LOCAL, REMOTE, TAGS, or a project's name in a
/// folder of several repositories.
package struct LogBranchChoices: Sendable, Equatable {
    package var title: String
    package var choices: [LogBranchChoice]
}

/// A project of the Project popover with its commits.
package struct LogProjectChoice: Sendable, Equatable {
    package var name: String
    package var commits: Int
    package var isOn: Bool
}

/// An author of the User popover.
package struct LogAuthorChoice: Sendable, Equatable {
    package var name: String
    /// The commits shown by the author; `nil` for `me`.
    package var commits: Int?
    package var isOn: Bool
}

/// A folder or a file of the Paths popover.
package struct LogPathChoice: Sendable, Equatable {
    /// The folder with its trailing slash, or the file, from the root.
    package var path: String
    /// The folder, or the file's name in its folder.
    package var title: String
    package var isFolder: Bool
    package var check: GroupCheck
    /// Whether a folder shows its files; `nil` for a file.
    package var isOpen: Bool?
    /// The folder itself, or the folder a file is listed under; `nil` for a file at the root.
    package var folder: String?
    /// The files of the folder or of the file's folder.
    package var siblings: [String]
}

/// The days of the Date popover's range: its fields' days, and whether the filter is a range.
package struct LogDateRange: Sendable, Equatable {
    package var from: Date
    package var to: Date
    package var isOn: Bool
    /// The fields show: the range is the filter, or `Select…` opened them.
    package var isShown: Bool
}

/// The Git log's filter popovers: which one is open, what each lists, and what a press in it does.
@Observable
package final class GitLogFilterMenu {
    /// The chip whose popover is open.
    package private(set) var open: GitLogChip?
    /// `Select…` of the Date popover opened the range fields.
    package private(set) var isRangeOpen = false
    /// Folders of the Paths popover opened to their files.
    private var openDirs: Set<String> = []
    /// Tracked files by folder, folders sorted, for the list they were grouped from: the Paths
    /// popover filters them on every key, and grouping thousands of files each time held it up.
    @ObservationIgnored private var pathIndex: (files: [String], folders: [(dir: String, files: [String])])?
    @ObservationIgnored private let store: GitLogStore

    /// Paths rows shown at once; typing finds the others.
    package static let pathRowsLimit = 400

    package init(store: GitLogStore) {
        self.store = store
    }

    /// True for a folder of several repositories: the Branch popover lists each project's branches.
    package var isMultiRepo: Bool {
        store.isMultiRepo
    }

    /// Marks the popover of `chip` open; Paths starts reading the tracked files.
    package func show(_ chip: GitLogChip) {
        open = chip
        if chip == .paths { Task { await store.loadTrackedFiles() } }
    }

    /// The open popover closed: the range fields close with it.
    package func closed() {
        open = nil
        isRangeOpen = false
    }

    /// The × of `chip`: the log shows everything again for it.
    package func clear(_ chip: GitLogChip) {
        switch chip {
        case .project: chooseAllProjects()
        case .branch: chooseAllBranches()
        case .user: store.filters.author = nil
        case .date: store.filters.date = nil
        case .paths: store.filters.paths = []
        }
    }

    // MARK: - Values

    /// The Branch chip's value: none for all branches, the one branch with its project, the first of several and
    /// how many more.
    package static func branchesValue(_ branches: [LogBranch]) -> String? {
        guard let first = branches.first else { return nil }
        let name = first.project.map { "\(first.ref) · \($0)" } ?? first.ref
        return branches.count == 1 ? name : "\(name) +\(branches.count - 1)"
    }

    /// The Project chip's value: none for all projects, the name of one, how many of several.
    package static func projectsValue(_ projects: Set<String>) -> String? {
        switch projects.count {
        case 0: nil
        case 1: projects.first
        default: "\(projects.count)"
        }
    }

    /// The Paths chip's value: none for all paths, the one path, the first of several and how many more.
    package static func pathsValue(_ paths: [String]) -> String? {
        guard let first = paths.first else { return nil }
        return paths.count == 1 ? first : "\(first) +\(paths.count - 1)"
    }

    // MARK: - Branch

    /// The branches and tags whose name holds `query`: LOCAL, REMOTE and TAGS of one repository, each project's
    /// of a folder of several; headings without any are left out.
    package func branchChoices(_ query: String) -> [LogBranchChoices] {
        let filters = store.filters
        guard store.isMultiRepo else {
            let groups: [(String, Ref.Kind)] = [("LOCAL", .local), ("REMOTE", .remote), ("TAGS", .tag)]
            return groups.compactMap { title, kind in
                let refs = store.refs.filter { $0.kind == kind && Self.matches($0.name, query) }
                guard !refs.isEmpty else { return nil }
                let choices = refs.map { ref in
                    let branch = LogBranch(ref: ref.name)
                    let favourite = store.project?.gitState.isFavourite(ref) ?? false
                    return LogBranchChoice(
                        ref: ref,
                        branch: branch,
                        isFavourite: favourite,
                        isOn: filters.contains(branch)
                    )
                }
                return LogBranchChoices(title: title, choices: choices)
            }
        }
        let kinds: [Ref.Kind] = [.local, .remote, .tag]
        return store.projects.compactMap { logProject in
            let name = logProject.name
            let refs = kinds.flatMap { kind in
                logProject.refs.filter { $0.kind == kind && Self.matches($0.name, query) }
            }
            guard !refs.isEmpty else { return nil }
            let owner = store.store(of: name)
            let choices = refs.map { ref in
                let branch = LogBranch(ref: ref.name, project: name)
                let favourite = owner?.gitState.isFavourite(ref) ?? false
                return LogBranchChoice(ref: ref, branch: branch, isFavourite: favourite, isOn: filters.contains(branch))
            }
            return LogBranchChoices(title: name.uppercased(), choices: choices)
        }
    }

    /// True while the log shows every branch.
    package var isAllBranches: Bool {
        store.filters.branches.isEmpty
    }

    /// All branches: the filter is cleared.
    package func chooseAllBranches() {
        store.filters.branches = []
    }

    /// A press on a branch: one of several in the filter leaves it, any other becomes the filter alone.
    package func choose(_ choice: LogBranchChoice) {
        store.chooseBranch(choice.branch)
    }

    // MARK: - Project

    /// Every project with its commits, ticked when in the filter.
    package func projectChoices() -> [LogProjectChoice] {
        let chosen = store.filters.projects
        let counts = store.projectCounts
        return store.projects.map {
            LogProjectChoice(name: $0.name, commits: counts[$0.name] ?? 0, isOn: chosen.contains($0.name))
        }
    }

    /// The commits of every project together, for All projects.
    package var allProjectCommits: Int {
        store.projectCounts.values.reduce(0, +)
    }

    /// True while the log shows every project.
    package var isAllProjects: Bool {
        store.filters.projects.isEmpty
    }

    /// All projects: none ticked.
    package func chooseAllProjects() {
        store.filters.projects = []
    }

    /// Ticks the project `name`, or unticks it.
    package func toggleProject(_ name: String) {
        var projects = store.filters.projects
        if projects.remove(name) == nil { projects.insert(name) }
        store.filters.projects = projects
    }

    // MARK: - User

    /// `me`, the repository's `user.name`, when it matches `query`; `nil` without one.
    package func meChoice(_ query: String) -> LogAuthorChoice? {
        guard let me = store.userName, Self.matches("me \(me)", query) else { return nil }
        return LogAuthorChoice(name: me, commits: nil, isOn: store.filters.author == me)
    }

    /// The authors whose name holds `query`, most commits first.
    package func authorChoices(_ query: String) -> [LogAuthorChoice] {
        let current = store.filters.author
        return store.authors.filter { Self.matches($0.name, query) }.map {
            LogAuthorChoice(name: $0.name, commits: $0.commits, isOn: current == $0.name)
        }
    }

    /// Shows the commits of `name` alone.
    package func chooseAuthor(_ name: String) {
        store.filters.author = name
    }

    // MARK: - Date

    /// The presets of the Date popover, in order.
    package static let datePresets: [LogDateFilter] = [.last24Hours, .last7Days, .last30Days]

    /// The current Date filter.
    package var date: LogDateFilter? {
        store.filters.date
    }

    /// The range fields: the filter's days when it is a range, else yesterday to `now`.
    package func rangeChoice(now: Date = Date(), calendar: Calendar = .current) -> LogDateRange {
        if case .range(let from, let to) = store.filters.date {
            return LogDateRange(from: from, to: to, isOn: true, isShown: true)
        }
        let from = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        return LogDateRange(from: from, to: now, isOn: false, isShown: isRangeOpen)
    }

    /// Shows the commits of a preset.
    package func chooseDate(_ filter: LogDateFilter) {
        store.filters.date = filter
    }

    /// Shows the commits of the days from one to the other, whichever comes first.
    package func chooseRange(_ one: Date, _ other: Date) {
        store.filters.date = .range(from: min(one, other), to: max(one, other))
    }

    /// `Select…`: opens or closes the range fields without closing the popover.
    package func toggleRange() {
        isRangeOpen.toggle()
    }

    // MARK: - Paths

    /// The folders and files that match `query`, a folder's files under it while it is open or `query` is set, at
    /// most ``pathRowsLimit`` rows; `nil` while the tracked files are read.
    package func pathChoices(_ query: String) -> [LogPathChoice]? {
        guard let files = store.trackedFiles else { return nil }
        let chosen = store.filters.paths
        let folders = foldersOfPaths(files)
        var rows: [LogPathChoice] = []
        var budget = Self.pathRowsLimit
        for (dir, inside) in folders where !dir.isEmpty && budget > 0 {
            let shown = query.isEmpty || Self.matches(dir, query) ? inside : inside.filter { Self.matches($0, query) }
            guard query.isEmpty || Self.matches(dir, query) || !shown.isEmpty else { continue }
            let on = chosen.contains(dir)
            let some = !on && inside.contains { chosen.contains($0) }
            let open = openDirs.contains(dir) || !query.isEmpty
            rows.append(
                LogPathChoice(
                    path: dir,
                    title: dir,
                    isFolder: true,
                    check: on ? .all : (some ? .some : .none),
                    isOpen: open,
                    folder: dir,
                    siblings: inside
                )
            )
            budget -= 1
            guard open else { continue }
            for file in shown.prefix(budget) {
                rows.append(fileChoice(file, folder: dir, siblings: inside, folderOn: on))
                budget -= 1
            }
        }
        let rootFiles = folders.first { $0.dir.isEmpty }?.files ?? []
        for file in rootFiles where Self.matches(file, query) && budget > 0 {
            rows.append(fileChoice(file, folder: nil, siblings: [], folderOn: false))
            budget -= 1
        }
        return rows
    }

    /// Opens a folder of the Paths popover to its files, or closes it.
    package func toggleFolder(_ dir: String) {
        if openDirs.remove(dir) == nil { openDirs.insert(dir) }
    }

    /// Checks or unchecks a path; a file of a checked folder unchecks the folder and keeps its other files.
    package func togglePath(_ choice: LogPathChoice) {
        let path = choice.path
        let folder = choice.folder
        let siblings = choice.siblings
        var paths = store.filters.paths
        if path == folder {
            if paths.contains(path) {
                paths.removeAll { $0 == path }
            } else {
                paths.removeAll { siblings.contains($0) }
                paths.append(path)
            }
        } else if let folder, paths.contains(folder) {
            paths.removeAll { $0 == folder }
            paths += siblings.filter { $0 != path }
        } else if paths.contains(path) {
            paths.removeAll { $0 == path }
        } else {
            paths.append(path)
        }
        store.filters.paths = paths
    }

    private func fileChoice(_ file: String, folder: String?, siblings: [String], folderOn: Bool) -> LogPathChoice {
        let on = folderOn || store.filters.paths.contains(file)
        return LogPathChoice(
            path: file,
            title: folder.map { String(file.dropFirst($0.count)) } ?? file,
            isFolder: false,
            check: on ? .all : .none,
            isOpen: nil,
            folder: folder,
            siblings: siblings
        )
    }

    private func foldersOfPaths(_ files: [String]) -> [(dir: String, files: [String])] {
        if let pathIndex, pathIndex.files == files { return pathIndex.folders }
        var byFolder: [String: [String]] = [:]
        for file in files {
            byFolder[file.lastIndex(of: "/").map { String(file[...$0]) } ?? "", default: []].append(file)
        }
        let folders = byFolder.keys.sorted().map { (dir: $0, files: byFolder[$0] ?? []) }
        pathIndex = (files, folders)
        return folders
    }

    private static func matches(_ text: String, _ query: String) -> Bool {
        query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }
}
