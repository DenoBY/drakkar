import DrakkarModel
import DrakkarProtocol
import Foundation

extension ConnectionsStore {
    /// Binds a folder to the agents of projects, from the next call of an agent and the next run on; a
    /// run under way ends with what it started with, and an agent gets a secret when it starts.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - binding: Its projects, by folder.
    ///   - notifying: Whether a notice with Undo tells of the automations it stopped; Undo itself tells nothing.
    /// - Returns: The automations it stopped, by name.
    /// - Throws: `AutomationActionError.refused`.
    @discardableResult
    package func bind(
        folder: String,
        to binding: ConnectionBinding,
        notifying: Bool = true
    ) async throws(AutomationActionError) -> [String] {
        try await bind(.folder(folder), to: binding, notifying: notifying)
    }

    /// Binds a connection to the agents of projects beside its folder's, as ``bind(folder:to:notifying:)``.
    @discardableResult
    package func bind(
        connection: String,
        to binding: ConnectionBinding,
        notifying: Bool = true
    ) async throws(AutomationActionError) -> [String] {
        try await bind(.connection(connection), to: binding, notifying: notifying)
    }

    func bind(
        _ target: ConnectionBindingChange.Target,
        to binding: ConnectionBinding,
        notifying: Bool
    ) async throws(AutomationActionError) -> [String] {
        guard let book else { throw .noSuchAutomation }
        let was = self.binding(of: target)
        let stopped = automations(stoppedBy: binding, of: target).map(\.name)
        let item: ConnectionListItem =
            switch target {
            case .folder(let name): .folder(name)
            case .connection(let name): .connection(name)
            }
        try await calling { () async throws(HostError) in try await book.bind(item, to: binding) }
        await refresh()
        // A binding changes nothing anybody has to undo, unless it stopped automations.
        guard notifying, !stopped.isEmpty else { return stopped }
        let change = ConnectionBindingChange(
            target: target,
            binding: binding,
            names: sentenceNames(of: binding),
            was: was,
            stopped: stopped
        )
        app?.noticeCenter.post(.automation(.bound(change)), category: nil, in: .settings)
        return stopped
    }

    /// Undo of a binding a notice told of: the folder or the connection is bound as it was, quietly.
    package func undoBinding(_ change: ConnectionBindingChange) async throws(AutomationActionError) {
        _ = try await bind(change.target, to: change.was, notifying: false)
    }

    /// The automations a new binding of `target` stops, by name.
    package func automations(stoppedBy binding: ConnectionBinding, of target: ConnectionBindingChange.Target)
        -> [Automation]
    {
        automations(losingWith: bindings(with: binding, of: target))
    }

    /// The binding `target` has now.
    package func binding(of target: ConnectionBindingChange.Target) -> ConnectionBinding {
        switch target {
        case .folder(let name): snapshot.bindings.folder(name)
        case .connection(let name): snapshot.bindings.own(name)
        }
    }

    func bindings(with binding: ConnectionBinding, of target: ConnectionBindingChange.Target)
        -> ConnectionBindings
    {
        switch target {
        case .folder(let name): snapshot.bindings.binding(folder: name, to: binding)
        case .connection(let name): snapshot.bindings.binding(connection: name, to: binding)
        }
    }

    /// The name of the project at `path`, as its tab shows it.
    package func projectName(at path: String) -> String {
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let key = ConnectionReach.key(path)
        let open = app?.windowsApp.projects.first {
            ConnectionReach.key(Self.projectPath(of: $0.project.root)) == key
        }
        return open?.project.name ?? app?.knownProjectsList.knownProject(at: root)?.name ?? root.lastPathComponent
    }

    /// The names of the projects `binding` holds, as the page lists them: in the order of the tabs, a project not open
    /// by its folder's name; for all projects, their one name.
    package func bindingNames(of binding: ConnectionBinding) -> [String] {
        guard !binding.allProjects else { return [Self.allProjectsName] }
        let open = (app?.windowsApp.projects ?? []).compactMap {
            ConnectionReach.key(Self.projectPath(of: $0.project.root))
        }
        let rank = Dictionary(open.enumerated().map { ($1, $0) }) { first, _ in first }
        let projects = binding.projects.compactMap(ConnectionReach.key).sorted { one, other in
            (rank[one] ?? Int.max, projectName(at: one)) < (rank[other] ?? Int.max, projectName(at: other))
        }
        return projects.map(projectName(at:))
    }

    /// ``bindingNames(of:)`` within a sentence: `Agents of every project`.
    package func sentenceNames(of binding: ConnectionBinding) -> [String] {
        binding.allProjects ? [Self.everyProject] : bindingNames(of: binding)
    }

    package static let allProjectsName = "All projects"
    package static let everyProject = "every project"

    /// What the page calls Scratch.
    package static let scratchName = "Scratch"

    /// The folder of the project at `root` as automations and bindings keep it.
    package static func projectPath(of root: URL) -> String {
        root.path(percentEncoded: false)
    }

    /// `names` short enough for a row: `Primrose, Shop`, or the first two and how many more, `Primrose, Shop +2`.
    package static func chip(_ names: [String]) -> String {
        guard names.count > 2 else { return names.joined(separator: ", ") }
        return names.prefix(2).joined(separator: ", ") + " +\(names.count - 2)"
    }

    /// `names` as a sentence: `Primrose`, `Primrose and Shop`, `Primrose, Shop and Scratch`.
    package static func sentence(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
