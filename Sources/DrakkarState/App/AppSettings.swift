import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the settings need from the app: the stores whose repositories the background fetch fetches.
@MainActor
protocol AppSettingsDelegate: AnyObject {
    var allStores: [ProjectStore] { get }
    func stores(at root: URL) -> [ProjectStore]
}

/// The app's settings: the ones in force, their saves in order, what follows a change of them, and the background
/// fetch they time.
@Observable
package final class AppSettings {
    package internal(set) var settings = Settings() {
        didSet { noticeCenter.settings = settings.notifications }
    }
    @ObservationIgnored private var echoes = SettingsEchoes()
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    private let storage: any SettingsStore
    private let fetcher: RepositoryFetcher
    private let commandShortcut: CommandShortcut
    private let noticeCenter: NoticeCenter
    /// The flows, whose sync follows the default flow.
    private let flows: FlowsStore
    /// The proxy of the agents, which follows its setting; `nil` without its services.
    private let agentProxy: AgentProxyStore?
    /// The app, which lists the stores to fetch.
    @ObservationIgnored weak var delegate: (any AppSettingsDelegate)?

    private static let log = DrakkarLog(.app)
    private static let activationFetchAge = Duration.seconds(60)

    init(
        storage: any SettingsStore,
        fetcher: RepositoryFetcher,
        commandShortcut: @escaping CommandShortcut,
        noticeCenter: NoticeCenter,
        flows: FlowsStore,
        agentProxy: AgentProxyStore?
    ) {
        self.storage = storage
        self.fetcher = fetcher
        self.commandShortcut = commandShortcut
        self.noticeCenter = noticeCenter
        self.flows = flows
        self.agentProxy = agentProxy
    }

    /// The shortcuts ``settings`` give the commands a text names.
    package var commandKeys: CommandKeys {
        let (shortcut, keymap) = (commandShortcut, settings.keymap)
        return { shortcut($0, keymap) }
    }

    /// Takes the saved settings, at the start.
    func load() async {
        settings = await storage.load()
    }

    /// Tabs with a working agent close without asking from now on ("Don't ask again" in Close ✻ name?).
    func stopAskingBeforeClosingTab() {
        var updated = settings
        updated.askBeforeClosingWorkingAgent = false
        saveSoon(updated)
    }

    /// Stops asking before panes and tabs with a running program close.
    ///
    /// "Don't ask again" in Close the pane? and Close the tab?.
    func stopAskingBeforeClosingPane() {
        var updated = settings
        updated.askBeforeClosingRunningPane = false
        saveSoon(updated)
    }

    /// Stops asking before quitting ("Don't ask again" in the quit confirmation).
    package func stopAskingBeforeQuit() async {
        var updated = settings
        updated.askBeforeQuitWhileWorking = false
        await save(updated)
    }

    /// Saves new settings; listeners, this store included, get them through the settings stream.
    package func save(_ updated: Settings) async {
        settings = updated
        echoes.saved(updated)
        await queueWrite(updated).value
    }

    /// Takes new settings at once and saves them in a task: until the store notes them, the stream's echo of an
    /// earlier save would put back what they replace.
    package func saveSoon(_ updated: Settings) {
        settings = updated
        echoes.saved(updated)
        queueWrite(updated)
    }

    @discardableResult
    private func queueWrite(_ updated: Settings) -> Task<Void, Never> {
        let earlier = lastWrite
        let write = Task {
            await earlier?.value
            await writeSettings(updated)
        }
        lastWrite = write
        return write
    }

    private func writeSettings(_ updated: Settings) async {
        do {
            try await storage.save(updated)
        } catch {
            Self.log.error("Saving settings failed", error: error)
        }
    }

    // MARK: - Stream and fetch

    /// Follows the settings other clients save: takes them, and restarts what follows them.
    ///
    /// - Returns: The task that follows them.
    func listen() -> Task<Void, Never> {
        let store = storage
        return Task { [weak self] in
            for await settings in await store.changes() {
                guard let self else { return }
                guard self.echoes.shouldApply(settings) else { continue }
                let fetchChanged = settings.fetchIntervalMinutes != self.settings.fetchIntervalMinutes
                let flowChanged = settings.defaultFlow != self.settings.defaultFlow
                let proxyChanged = settings.agentProxy != self.settings.agentProxy
                self.settings = settings
                if proxyChanged { self.agentProxy?.settingChanged(settings.agentProxy) }
                if fetchChanged { self.restartFetch() }
                if flowChanged { self.flows.scheduleSync() }
            }
        }
    }

    func restartFetch() {
        fetchTask?.cancel()
        guard let interval = FetchScheduler.interval(from: settings) else { return }
        let reports = FetchScheduler(fetcher: fetcher).reports(every: interval) { [weak self] in
            await self?.repositoryRoots() ?? []
        }
        fetchTask = Task { [weak self] in
            for await report in reports {
                for store in self?.delegate?.stores(at: report.repository) ?? [] {
                    await store.gitState.refresh(after: report.outcome)
                }
            }
        }
    }

    /// Stops the background fetch, as the quit does.
    func stopFetch() {
        fetchTask?.cancel()
    }

    /// Fetches the repository of a window that just came to the front, so ↓ in the branch widget is current.
    ///
    /// Skipped when background fetch is off or the repository was fetched less than a minute ago.
    /// A failure is only logged, like in the interval fetch; a fetch that moved no ref reads only the
    /// copies no folder watch follows (``ProjectGitState/refresh(after:)``).
    ///
    /// - Returns: The task that fetches and refreshes; `nil` when no fetch starts.
    @discardableResult
    package func fetchOnActivation(of window: WindowModel) -> Task<Void, Never>? {
        guard FetchScheduler.interval(from: settings) != nil, let project = window.selectedProject else { return nil }
        let roots = ([project] + project.members).filter(\.repository.isGit).map(\.project.root)
        guard !roots.isEmpty else { return nil }
        let fetcher = fetcher
        return Task { [weak self] in
            for root in roots {
                let outcome: FetchOutcome
                do {
                    outcome = try await fetcher.fetch(root, unlessFetchedWithin: Self.activationFetchAge)
                } catch {
                    Self.log.error("Activation fetch failed", error: error)
                    continue
                }
                for store in self?.delegate?.stores(at: root) ?? [] {
                    await store.gitState.refresh(after: outcome)
                }
            }
        }
    }

    /// The repositories to fetch: of every store, members included, each once.
    private func repositoryRoots() -> [URL] {
        var seen = Set<String>()
        return (delegate?.allStores ?? []).filter { $0.repository.isGit }.map(\.project.root).filter {
            seen.insert(PathKey.normalized($0)).inserted
        }
    }
}

extension AppSettings: ProjectSettingsApp {}
