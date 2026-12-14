import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// The Sessions mode of one project: the list with its filters, and the session being read.
///
/// Sessions come from ``SessionStore`` for the project root and its workspaces on every machine the project has a
/// place on, each through its place's store; whether they run comes from that place's panes and its agent's running
/// processes. A server that does not answer lists what it last told. The store follows the files only between
/// ``resume()`` and ``pause()``, while the mode is on screen.
@MainActor
@Observable
package final class SessionsStore {
    /// Every session of the project's folders on every machine, newest first.
    package private(set) var summaries: [SessionSummary] = []
    /// Running agent processes of every machine.
    package private(set) var liveSessions: [AgentPresence] = []
    /// Each place's sessions as last listed, by its machine: a project has one place on each.
    private var listedByPlace: [HostID: [SessionSummary]] = [:]
    /// Each place's running agent processes, by its machine.
    private var liveByPlace: [HostID: [AgentPresence]] = [:]
    /// False until the first list arrived.
    package private(set) var isLoaded = false
    /// True while the filters give way to a session asked for: the user's choice of Favourites stays saved.
    private var isShowingAskedSession = false
    package var filter = SessionFilter() {
        didSet {
            if filter != oldValue { renamingID = nil }
            if filter.favouritesOnly != oldValue.favouritesOnly, !isShowingAskedSession {
                let isOn = filter.favouritesOnly
                project.updatePreferences { $0.favouritesOnly = isOn }
            }
        }
    }
    /// Ids of the sessions starred in this project; kept with the app state, not in the agent's files.
    package private(set) var favourites: Set<String> = []
    /// The selected row; its actions show on it.
    package private(set) var selectedID: String?
    /// The row whose title is a rename field.
    package private(set) var renamingID: String?
    /// The note under the rename field on where else the new title shows.
    package var renameNote: String {
        project.services.sessions.renameNote
    }
    /// The session open on the Session screen; `nil` shows the list.
    package private(set) var viewer: SessionViewer?
    /// Counts the times the selected row was asked into view: the reader may have scrolled away from it since.
    package private(set) var revealRequests = 0
    /// The list as the filters leave it, worked out off the main actor while the mode is on
    /// screen; `nil` until the first one is ready.
    package private(set) var listed: SessionListing?
    /// True once the first list has taken longer than the loading delay: the screens say it is loading rather than
    /// show an empty list, and a quick list shows nothing in between.
    package private(set) var isLoadingShown = false

    @ObservationIgnored package let project: ProjectStore
    @ObservationIgnored private var listingTask: Task<Void, Never>?
    /// How long the first list may take before the screens say it is loading.
    @ObservationIgnored private let loadingDelay: Duration
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    /// What the list follows of each place, by its machine.
    @ObservationIgnored private var follows: [HostID: PlaceFollow] = [:]
    /// The machine of the place each listed session ran in: its store is looked up in the project's places when asked,
    /// so a place that closed is not held.
    @ObservationIgnored private var owners: [String: HostID] = [:]
    @ObservationIgnored private var isFollowing = false
    /// Changes on every resume and pause, so observations of an earlier round stop.
    @ObservationIgnored private var followGeneration = 0

    private static let log = DrakkarLog(.sessions)

    /// Creates the store of `project` with its saved favourites; nothing is read until ``resume()``.
    package init(project: ProjectStore, loadingDelay: Duration = .milliseconds(300)) {
        self.project = project
        self.loadingDelay = loadingDelay
        if let saved = project.app?.preferences(for: project.project.root) {
            favourites = Set(saved.favouriteSessions)
            filter.favouritesOnly = saved.favouritesOnly
        }
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        for follow in follows.values { follow.cancel() }
        listingTask?.cancel()
        loadingTask?.cancel()
    }

    // MARK: - Following the files

    /// Starts following transcripts and running processes, as the mode comes on screen.
    package func resume() {
        guard !isFollowing else { return }
        isFollowing = true
        followGeneration += 1
        followSessionRequest(generation: followGeneration)
        followSummaries(generation: followGeneration)
        followListing(generation: followGeneration)
        showLoadingIfSlow()
        viewer?.resume()
    }

    /// Sets ``isLoadingShown`` once the first list has not come within the loading delay.
    private func showLoadingIfSlow() {
        guard listed == nil, !isLoadingShown else { return }
        let delay = loadingDelay
        loadingTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, let self, self.listed == nil else { return }
            self.isLoadingShown = true
        }
    }

    /// Takes what ``ProjectStore/showSession(_:)`` asks, which with the mode already on screen, under the Inbox, comes
    /// with no resume.
    private func followSessionRequest(generation: Int) {
        guard isFollowing, generation == followGeneration else { return }
        withObservationTracking {
            _ = project.sessionToShow
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSessionRequest(generation: generation) }
        }
        takeSessionRequest()
    }

    /// Shows the asked session's row, the list rather than a session, and takes off only the filters that hide it.
    ///
    /// Until the list holds the session the request waits: it was asked for by a list of the same sessions.
    private func takeSessionRequest() {
        guard let id = project.sessionToShow, let row = untimedRows().first(where: { $0.id == id }) else { return }
        project.sessionToShow = nil
        isShowingAskedSession = true
        filter = filter.showing(row)
        isShowingAskedSession = false
        if viewer != nil { closeViewer() }
        select(id)
        renamingID = nil
        revealRequests += 1
    }

    /// Stops following the files while the mode is off screen; what was read stays.
    ///
    /// A session still asked for is dropped: left, it would take the selection and the filters much later.
    package func pause() {
        isFollowing = false
        project.sessionToShow = nil
        followGeneration += 1
        for follow in follows.values { follow.cancel() }
        follows = [:]
        listingTask?.cancel()
        listingTask = nil
        loadingTask?.cancel()
        loadingTask = nil
        viewer?.pause()
    }

    /// What the list follows of one place: its transcripts in its folders, and its agent's running processes.
    private struct PlaceFollow {
        var scope: SessionScope
        /// The scope the place's list was last read for.
        var listedScope: SessionScope?
        var summaries: Task<Void, Never>
        var live: Task<Void, Never>

        func cancel() {
            summaries.cancel()
            live.cancel()
        }
    }

    /// Follows the transcripts of the project's folders on each of its machines, again whenever its places or their
    /// folders change.
    ///
    /// Each observation fires once; one from before the last pause or resume carries an old
    /// `generation` and stops instead of starting a second chain.
    private func followSummaries(generation: Int) {
        guard isFollowing, generation == followGeneration else { return }
        // Places and workspaces come and go; the list follows their folders.
        let places = withObservationTracking {
            project.placeGroup.map { ($0, $0.sessionScope) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSummaries(generation: generation) }
        }
        let wanted = Set(places.map { $0.0.place.hostId })
        // A place gone while the list was off screen is let go of too.
        for key in Set(follows.keys).union(listedByPlace.keys).union(liveByPlace.keys) where !wanted.contains(key) {
            follows.removeValue(forKey: key)?.cancel()
            listedByPlace[key] = nil
            liveByPlace[key] = nil
        }
        for (store, scope) in places {
            let key = store.place.hostId
            if let follow = follows[key], follow.scope == scope { continue }
            follows[key]?.cancel()
            // Until a server answers, its place lists what it last told.
            if listedByPlace[key] == nil, store.isServerPlace, let known = store.listedSessions {
                listedByPlace[key] = known
            }
            follows[key] = follow(store, in: scope)
        }
        merge()
    }

    private func follow(_ store: ProjectStore, in scope: SessionScope) -> PlaceFollow {
        let sessions = store.services.sessions
        let updates = sessions.sessionUpdates(in: scope)
        let live = sessions.liveSessionUpdates()
        return PlaceFollow(
            scope: scope,
            listedScope: follows[store.place.hostId]?.listedScope,
            summaries: Task { [weak self, weak store] in
                for await summaries in updates {
                    guard let self, let store else { return }
                    self.received(summaries, of: store, in: scope)
                }
            },
            live: Task { [weak self, weak store] in
                for await presences in live {
                    guard let self, let store else { return }
                    let key = store.place.hostId
                    if self.liveByPlace[key] != presences {
                        self.liveByPlace[key] = presences
                        self.merge()
                    }
                }
            }
        )
    }

    private func received(_ list: [SessionSummary], of store: ProjectStore, in scope: SessionScope) {
        let key = store.place.hostId
        // The list is there once this Mac's place listed: a server's may take its time.
        if store === project.tabStore { isLoaded = true }
        let sameScope = follows[key]?.listedScope == scope
        follows[key]?.listedScope = scope
        if store.isServerPlace { store.noteListedSessions(list) }
        guard list != listedByPlace[key] else { return }
        let before = listedByPlace[key] ?? []
        listedByPlace[key] = list
        merge()
        if sameScope { pruneFavourites(listedBefore: before, now: list) }
        if let viewer, let fresh = summaries.first(where: { $0.id == viewer.summary.id }) {
            viewer.update(fresh)
        }
        takeSessionRequest()
    }

    /// The sessions and running processes of every place as one list, newest first: this Mac's place first where a
    /// session is listed twice.
    private func merge() {
        var merged: [SessionSummary] = []
        var owners: [String: HostID] = [:]
        var live: [AgentPresence] = []
        for store in project.placeGroup {
            let key = store.place.hostId
            for summary in listedByPlace[key] ?? [] where owners[summary.id] == nil {
                owners[summary.id] = key
                merged.append(summary)
            }
            live += liveByPlace[key] ?? []
        }
        merged.sort { $0.updatedAt > $1.updatedAt }
        self.owners = owners
        if summaries != merged { summaries = merged }
        if liveSessions != live { liveSessions = live }
    }

    // MARK: - The machines of the sessions

    /// The store of the place session `id` ran in, on its machine: this store's for one it does not list.
    package func store(ofSession id: String) -> ProjectStore {
        guard let host = owners[id] else { return project }
        return project.placeGroup.first { $0.place.hostId == host } ?? project
    }

    /// True when session `id` ran on a server that does not answer now: its row shows what the server last told, and
    /// nothing goes to it.
    package func isOffline(_ id: String) -> Bool {
        let store = store(ofSession: id)
        return store.isServerPlace && !store.isPlaceLive
    }

    /// Shows the place of `store` in the project's tab, before something opens there.
    private func show(_ store: ProjectStore) {
        let tab = project.tabStore
        if tab.shownStore !== store { tab.showPlace(store) }
    }

    // MARK: - The list

    /// Rows of the list as the filters leave them, by day, worked out now on the main actor.
    ///
    /// The screens show ``listed`` instead, which is worked out off the main actor.
    package func listing(now: Date = Date(), calendar: Calendar = .current) -> SessionListing {
        let listing = SessionListing(rows: untimedRows(), filter: filter, now: now, calendar: calendar)
        return listing.timed(now: now, calendar: calendar)
    }

    /// Works ``listed`` out again whenever the sessions, the filters or the panes running them change.
    ///
    /// Where each session ran and whether it runs are read here, on the main actor. Sorting,
    /// filtering, the day headings and the times run off it: with thousands of sessions they held
    /// up typing in the filter. A newer change cancels the work for an older one.
    private func followListing(generation: Int) {
        guard isFollowing, generation == followGeneration else { return }
        let (rows, filter, isLoaded) = withObservationTracking {
            (untimedRows(), self.filter, self.isLoaded)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followListing(generation: generation) }
        }
        listingTask?.cancel()
        // A listing of the sessions not yet read would show No sessions for a moment.
        guard isLoaded else { return }
        listingTask = Task { [weak self] in
            let listing = await SessionListing.make(rows, filter: filter, now: Date(), calendar: .current)
            // Re-check after await: a newer change or a pause may have come meanwhile.
            guard !Task.isCancelled, let self, generation == self.followGeneration else { return }
            self.listed = listing
            self.loadingTask?.cancel()
            self.loadingTask = nil
            if self.isLoadingShown { self.isLoadingShown = false }
        }
    }

    /// Every session with where it ran and whether it runs, without the time column, each on its own machine.
    func untimedRows() -> [SessionRow] {
        var places: [HostID: SessionPlaces] = [:]
        let asked = askConversations()
        return summaries.map { summary in
            let store = store(ofSession: summary.id)
            let key = store.place.hostId
            var resolver = places[key] ?? SessionPlaces(project: store)
            let place = resolver.place(of: summary.cwd)
            places[key] = resolver
            return Self.marked(
                SessionRow(
                    summary: summary,
                    place: place,
                    liveness: store.liveness(of: summary.id, live: liveByPlace[key] ?? []),
                    when: "",
                    isFavourite: favourites.contains(summary.id)
                ),
                asked: asked[summary.id]
            )
        }
    }

    /// The conversations about code of every place of the project, finished ones too, by session.
    private func askConversations() -> [String: AskConversation] {
        var found: [String: AskConversation] = [:]
        for store in project.placeGroup {
            for conversation in store.ask.conversations { found[conversation.sessionID] = conversation }
        }
        return found
    }

    /// `row` as the conversation about code it is: titled by its first question unless renamed, marked `ask`.
    private static func marked(_ row: SessionRow, asked conversation: AskConversation?) -> SessionRow {
        guard let conversation else { return row }
        var row = row
        row.ask = SessionAsk(places: conversation.places)
        if row.summary.titleSource != .custom, !conversation.title.isEmpty { row.summary.title = conversation.title }
        return row
    }

    /// The selected row among `rows`, or the first one when the selection is filtered away.
    package func selectedRow(in rows: [SessionRow]) -> SessionRow? {
        rows.first { $0.id == selectedID } ?? rows.first
    }

    /// Selects a row.
    package func select(_ id: String) {
        guard selectedID != id else { return }
        selectedID = id
        renamingID = nil
    }

    /// Moves the selection up or down the list (↑ ↓).
    ///
    /// It starts from the row shown selected: with nothing picked yet that is the first one, so
    /// the first ↓ already moves.
    package func moveSelection(by offset: Int, in rows: [SessionRow]) {
        guard let current = selectedRow(in: rows), let index = rows.firstIndex(where: { $0.id == current.id })
        else { return }
        select(rows[min(max(index + offset, 0), rows.count - 1)].id)
    }

    /// Resets the text, branch, Live only and Favourites filters; the sdk toggle stays.
    package func clearFilters() {
        filter = SessionFilter(showsSDK: filter.showsSDK)
    }

    // MARK: - Favourites

    /// Stars a session, or takes its star off (★, Add to / Remove from favourites).
    ///
    /// The star follows the session id: a rename keeps it, Continue and Fork start a new id.
    package func toggleFavourite(_ id: String) {
        if favourites.remove(id) == nil { favourites.insert(id) }
        saveFavourites()
    }

    /// The session the menu item stars: the one open on the Session screen, or the selected row of the list.
    package var favouriteTarget: String? {
        if let viewer { return viewer.summary.id }
        guard let rows = listed?.rows else { return nil }
        return selectedRow(in: rows)?.id
    }

    /// Drops the stars of sessions whose transcripts are gone: listed before by a place, no longer listed by it, nor
    /// by another place.
    ///
    /// A session missing from a list is no proof by itself: the folders of another scope, as after
    /// a move of the workspaces' location, do not hold it, and a session moved to another machine is listed there. An
    /// empty list of the place is none either: an unreadable folder of the agent lists nothing, and would erase every
    /// star of that place.
    ///
    /// A star whose transcript went while Drakkar was closed, as an agent deletes old ones on its own,
    /// is never listed and so stays saved. It shows nowhere: stars and their count come from the
    /// listed sessions.
    ///
    /// - Parameters:
    ///   - before: What the place listed before.
    ///   - list: What it lists now.
    private func pruneFavourites(listedBefore before: [SessionSummary], now list: [SessionSummary]) {
        guard !favourites.isEmpty, !list.isEmpty else { return }
        let gone = Set(before.map(\.id)).subtracting(summaries.map(\.id))
        let kept = favourites.subtracting(gone)
        guard kept != favourites else { return }
        favourites = kept
        saveFavourites()
    }

    private func saveFavourites() {
        let ids = favourites.sorted()
        project.updatePreferences { $0.favouriteSessions = ids }
    }

    // MARK: - Row actions

    /// The default action of a row (↵): Go to tab for a session in a tab, View for the others.
    package func open(_ row: SessionRow) {
        if case .inTab = row.liveness {
            goToTab(of: row)
        } else {
            view(row.summary)
        }
    }

    /// Shows the tab that runs the session of `row`, in its place.
    package func goToTab(of row: SessionRow) {
        let store = store(ofSession: row.id)
        show(store)
        store.goToTab(of: row.liveness)
    }

    /// Continues a session in a new tab of its place, on its machine.
    package func continueSession(_ row: SessionRow) async {
        guard row.continueProblem == nil, !isOffline(row.id) else { return }
        let store = store(ofSession: row.id)
        show(store)
        await store.reopen(row.summary, as: .continuing)
    }

    /// Starts a new conversation from a session in a new tab of its place, on its machine; the session stays as it is.
    package func fork(_ row: SessionRow) async {
        if case .removedWorkspace = row.place { return }
        guard !isOffline(row.id) else { return }
        let store = store(ofSession: row.id)
        show(store)
        await store.reopen(row.summary, as: .fork)
    }

    /// Turns the title of a row into a field.
    package func beginRename(_ id: String) {
        selectedID = id
        renamingID = id
    }

    /// Closes the rename field without renaming.
    package func cancelRename() {
        renamingID = nil
    }

    /// Renames a session the way the agent's own rename does (``SessionStore/rename(_:to:)``), on its machine.
    package func rename(_ id: String, to title: String) async {
        renamingID = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let session = summaries.first(where: { $0.id == id }), !trimmed.isEmpty, trimmed != session.title,
            !isOffline(id)
        else { return }
        do {
            try await store(ofSession: id).services.sessions.rename(session, to: trimmed)
        } catch {
            Self.log.error("Rename failed", error: error)
            project.notice = .failure(title: "Session not renamed", detail: error.message)
            return
        }
        // Re-check after await: the list may have been reloaded with the new title already, and
        // the Session screen may show another session by now.
        guard let owner = owners[id], var listed = listedByPlace[owner],
            let index = listed.firstIndex(where: { $0.id == id }), listed[index].title != trimmed
        else { return }
        // In the place's own list too: the next merge, on any place's news, builds the list from it.
        listed[index].title = trimmed
        listed[index].titleSource = .custom
        listedByPlace[owner] = listed
        merge()
        if let viewer, viewer.summary.id == id { viewer.update(listed[index]) }
    }

    // MARK: - The Session screen

    /// Opens a session on the Session screen (View); the transcript of a session of a server that does not answer is
    /// there alone.
    package func view(_ session: SessionSummary) {
        guard !isOffline(session.id) else { return }
        renamingID = nil
        selectedID = session.id
        let viewer = SessionViewer(summary: session, sessions: store(ofSession: session.id).services.sessions)
        self.viewer = viewer
        if isFollowing { viewer.resume() }
    }

    /// Goes back to the list from the Session screen.
    package func closeViewer() {
        viewer?.pause()
        viewer = nil
    }

    /// The row of a session: where it ran, whether it runs, its time.
    package func row(of session: SessionSummary, now: Date = Date(), calendar: Calendar = .current) -> SessionRow {
        let store = store(ofSession: session.id)
        let liveness = store.liveness(of: session.id, live: liveByPlace[store.place.hostId] ?? [])
        let isBusy = liveness.status?.isBusy ?? false
        return Self.marked(
            SessionRow(
                summary: session,
                place: store.place(of: session),
                liveness: liveness,
                when: SessionDates.when(session.updatedAt, isBusy: isBusy, now: now, calendar: calendar),
                isFavourite: favourites.contains(session.id)
            ),
            asked: askConversations()[session.id]
        )
    }
}

/// One session read on the Session screen; a live one grows as the agent writes.
@MainActor
@Observable
package final class SessionViewer {
    package private(set) var summary: SessionSummary
    /// The transcript; empty until it is read.
    package private(set) var items: [TranscriptItem] = []
    /// The prompts with what came of each, for the PROMPTS column.
    package private(set) var outline: [PromptOutline] = []
    package private(set) var isLoaded = false
    /// Set when the transcript could not be read.
    package private(set) var failure: String?
    /// The prompt at the top of the conversation; the screen keeps it current for the status bar.
    package var currentPrompt: Int?

    @ObservationIgnored private let sessions: any SessionStore
    @ObservationIgnored private var task: Task<Void, Never>?

    private static let log = DrakkarLog(.sessions)

    init(summary: SessionSummary, sessions: any SessionStore) {
        self.summary = summary
        self.sessions = sessions
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
    isolated deinit {
        task?.cancel()
    }

    /// Short id for the status bar: the first eight characters, as `7f3a2c1e`.
    package var shortID: String {
        String(summary.id.prefix(8))
    }

    func update(_ summary: SessionSummary) {
        if self.summary != summary { self.summary = summary }
    }

    /// Reads the transcript and follows what is appended to it.
    func resume() {
        guard task == nil else { return }
        let stream = sessions.followTranscript(at: summary.transcript)
        task = Task { [weak self] in
            do {
                for try await items in stream {
                    self?.show(items)
                }
            } catch is CancellationError {
                return
            } catch {
                Self.log.error("Transcript not read", error: error)
                self?.failure = "The transcript could not be read."
                self?.isLoaded = true
            }
        }
    }

    func pause() {
        task?.cancel()
        task = nil
    }

    private func show(_ items: [TranscriptItem]) {
        isLoaded = true
        failure = nil
        guard items != self.items else { return }
        self.items = items
        outline = PromptOutline.outline(of: items)
    }
}

extension SessionStoreError {
    /// What a notice says about the error.
    var message: String {
        switch self {
        case .emptyTitle: "The name is empty."
        case .readFailed(_, let reason), .writeFailed(_, let reason): reason
        }
    }
}
