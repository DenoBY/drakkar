import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What the projects' preferences need from the app: its stores and places, the clients of the servers, and the
/// names it shows projects and paths by.
@MainActor
protocol PreferencesDelegate: AnyObject {
    var allStores: [ProjectStore] { get }
    var placeStores: [ProjectStore] { get }
    var knownProjects: KnownProjects { get }
    func serverPlace(at root: String) -> (id: HostID, store: ProjectStore)?
    func projectOrMember(at root: URL) -> ProjectStore?
    func currentClient(of host: HostID) -> HostClient?
    func shownPath(_ path: URL, on host: HostID?) -> String
}

/// What is kept about each project, this Mac's and its places' on servers: read at the start, followed as other
/// clients change it, and changed for this and later launches.
@Observable
package final class Preferences {
    /// What this Mac keeps about its projects.
    @ObservationIgnored private(set) var entries: [ProjectPreferences] = [] {
        didSet { revision &+= 1 }
    }
    /// What each server keeps about the projects' places there, by its host id, as last read from it: the settings
    /// the project's machines share and the server's own (``preferences(for:)``).
    @ObservationIgnored var placePreferences: [HostID: [ProjectPreferences]] = [:] {
        didSet { revision &+= 1 }
    }
    /// Counts the changes of the projects' preferences: read before ``preferences(for:)`` by what must follow them,
    /// such as the folders a project leaves out, which the preferences themselves do not let observe.
    package private(set) var revision = 0
    /// The one way to each server's preferences of its places, by host (``ServerPreferences``).
    @ObservationIgnored var serverPreferences: [HostID: ServerPreferences] = [:]
    /// Roots, normalized, of the projects whose language servers the user answered with Not now.
    ///
    /// Not saved: the question comes back after a relaunch, and closing the project does not bring it back.
    package internal(set) var postponedLanguageServers: Set<String> = []
    /// Roots of the projects, normalized, whose "aren't set up" notice was shown since Drakkar started.
    @ObservationIgnored var notSetUpNoticed: Set<String> = []
    /// Where this Mac keeps them; `nil` keeps them only while Drakkar runs.
    let storage: (any ProjectPreferencesStorage)?
    let machines: MachineStore
    let noticeCenter: NoticeCenter
    /// The app's settings: the folders every project leaves out and the default flow.
    let appSettings: AppSettings
    /// The app, which knows the stores and the places.
    @ObservationIgnored weak var delegate: (any PreferencesDelegate)?

    private static let log = DrakkarLog(.app)

    init(
        storage: (any ProjectPreferencesStorage)?,
        machines: MachineStore,
        noticeCenter: NoticeCenter,
        appSettings: AppSettings
    ) {
        self.storage = storage
        self.machines = machines
        self.noticeCenter = noticeCenter
        self.appSettings = appSettings
    }

    /// Reads what this Mac keeps, at the start.
    func load() async {
        entries = await storage?.load() ?? []
    }

    /// What was saved about the project at `root`; empty for a project seen for the first time.
    ///
    /// A server's place reads what its server keeps: the settings the project's machines share, which come there by
    /// its replica, and the server's own, such as its setup; empty until the server first answers this run.
    package func preferences(for root: URL) -> ProjectPreferences {
        let key = PathKey.normalized(root)
        let entries = delegate?.serverPlace(at: key).map { placePreferences[$0.id] ?? [] } ?? self.entries
        return entries.first { PathKey.normalized($0.root) == key } ?? ProjectPreferences(root: root)
    }

    /// Roots of the projects whose preferences name the flow `slug`.
    func projectRoots(namingFlow slug: String) -> [URL] {
        entries.filter { $0.flow == slug }.map(\.root)
    }

    /// The flows the projects' checkouts name: this Mac's, then those on servers whose preferences the app read.
    func flowChoices() -> [FlowChoice] {
        let here = entries.compactMap { entry in
            entry.flow.map { FlowChoice(root: entry.root, host: nil, flow: $0) }
        }
        let there = placePreferences.flatMap { host, entries in
            entries.compactMap { entry in entry.flow.map { FlowChoice(root: entry.root, host: host, flow: $0) } }
        }
        return here + there
    }

    /// The flow slugs Settings and project preferences name, whether or not a flow has them.
    func namedFlowSlugs() -> Set<String> {
        Set(entries.compactMap(\.flow)).union([appSettings.settings.defaultFlow])
    }

    /// Replaces what is kept about a project, for this and later launches; a server's place keeps it on its server.
    func remember(_ entry: ProjectPreferences) {
        let key = PathKey.normalized(entry.root)
        if let place = delegate?.serverPlace(at: key) {
            rememberOnServer(entry, of: place)
            dropNotSetUpNotice(of: entry)
            return
        }
        let previous = entries.last { PathKey.normalized($0.root) == key } ?? ProjectPreferences(root: entry.root)
        entries.removeAll { PathKey.normalized($0.root) == key }
        if !entry.isEmpty { entries.append(entry) }
        var kept = entry
        // The host finds the entry by the root it is kept under.
        kept.root = previous.root
        storage?.keep(kept, previous: previous)
        dropNotSetUpNotice(of: entry)
    }

    /// Takes away the "aren’t set up" notice of the project `entry` is about once `entry` sets it up:
    /// Done in Workspace settings, Nothing to set up, or an agent's save on this Mac.
    func dropNotSetUpNotice(of entry: ProjectPreferences) {
        let key = PathKey.normalized(entry.root)
        let isNotice = { (notice: WorkspaceNotice) in
            guard case .notSetUp = notice.kind else { return false }
            return PathKey.normalized(notice.project) == key
        }
        let shown = noticeCenter.stacks.values.joined().filter { notice in
            if case .workspace(let workspace) = notice.content { isNotice(workspace) } else { false }
        }
        guard !shown.isEmpty, let project = delegate?.projectOrMember(at: entry.root),
            ProjectWorkspaceSettings.isSetUp(project.settings.files, preferences: entry)
        else { return }
        for notice in shown { noticeCenter.dismiss(notice.id, reason: .replaced) }
    }

    /// Follows what other clients change of this Mac's preferences on the host.
    ///
    /// - Returns: The task that follows them; `nil` without their storage.
    func listen() -> Task<Void, Never>? {
        guard let changes = storage?.changes() else { return nil }
        return Task { [weak self] in
            for await _ in changes { await self?.reload() }
        }
    }

    /// Reads the projects' preferences again after another client changed them on the host.
    ///
    /// A change made here while they are read wins: they are read again after it. A read that fails leaves
    /// them as they are.
    private func reload() async {
        guard let storage else { return }
        while true {
            let before = entries
            let read = await storage.load()
            // Re-check after await: a change made meanwhile went out after the read began.
            guard entries == before else { continue }
            guard let read else {
                return Self.log.error("Reading the projects' preferences again failed; they stay as they are")
            }
            guard read != before else { return }
            entries = read
            // Another machine's shared settings, such as starred branches, show without a relaunch.
            for store in delegate?.allStores ?? [] { store.takeSavedPreferences() }
            return
        }
    }
}

extension Preferences: SavedPreferencesApp {}
