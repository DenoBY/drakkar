import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Files in memory, by absolute path.
final class FakeProjectFiles: ProjectFiles, Sendable {
    let contents = Mutex<[String: Data]>([:])
    let trashed = Mutex<[String]>([])

    func put(_ url: URL, _ text: String) {
        contents.withLock { $0[url.path(percentEncoded: false)] = Data(text.utf8) }
    }

    func text(_ url: URL) -> String? {
        contents.withLock { $0[url.path(percentEncoded: false)] }.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// How many times git's file lists were read.
    let lists = Mutex(0)

    /// While true, git's file lists wait: a slow git that answers when the test says so.
    let listsHeld = Mutex(false)

    func list(in root: URL, isRepository: Bool, excluded: ExcludedFolders) async throws -> FileListing {
        lists.withLock { $0 += 1 }
        while listsHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        let prefix =
            root.path(percentEncoded: false).hasSuffix("/")
            ? root.path(percentEncoded: false) : root.path(percentEncoded: false) + "/"
        let files = contents.withLock {
            $0.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        return FileListing(files: files.sorted(), ignored: ignored.withLock { $0 })
    }

    func list(in root: URL, leavingOut folders: Set<String>, excluded: ExcludedFolders) async throws -> FileListing {
        let listing = try await list(in: root, isRepository: false, excluded: excluded)
        let outside = listing.files.filter { path in !folders.contains { path.hasPrefix($0 + "/") } }
        return FileListing(files: outside, ignored: listing.ignored)
    }

    /// Ignored entries every listing reports; folders end with `/`.
    let ignored = Mutex<[String]>([])
    /// Folders whose entries are set by hand, by absolute path without the trailing `/`; any other folder
    /// lists what ``contents`` holds under it.
    let folders = Mutex<[String: [FolderEntry]]>([:])
    /// Folders that cannot be read, by absolute path without the trailing `/`.
    let unreadable = Mutex<Set<String>>([])
    /// While true, folder reads wait: a slow read that ends when the test says so.
    let entriesHeld = Mutex<Bool>(false)
    let folderReads = Mutex<Int>(0)
    /// The ignored files every read finds, whatever the entries.
    let ignoredList = Mutex<[String]>([])
    /// Whether each read of the ignored files asked for the excluded folders too, in order.
    let ignoredReads = Mutex<[Bool]>([])
    /// While true, reads of the ignored files wait: a slow walk that ends when the test says so.
    let ignoredHeld = Mutex(false)

    func entries(of folder: URL) async throws -> [FolderEntry] {
        while entriesHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        folderReads.withLock { $0 += 1 }
        var path = folder.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        if unreadable.withLock({ $0.contains(path) }) { throw ProjectFilesError.failed("permission denied") }
        if let entries = folders.withLock({ $0[path] }) { return entries }
        let prefix = path + "/"
        var entries: [String: Bool] = [:]
        for file in contents.withLock({ Array($0.keys) }) where file.hasPrefix(prefix) {
            let rest = file.dropFirst(prefix.count)
            let name = rest.split(separator: "/").first.map(String.init) ?? String(rest)
            entries[name] = entries[name] == true || rest.contains("/")
        }
        return entries.map { FolderEntry(name: $0.key, isFolder: $0.value) }.sorted { $0.name < $1.name }
    }

    func ignoredFiles(_ entries: [String], in root: URL, limit: Int, excluded: ExcludedFolders?) async throws
        -> [String]
    {
        ignoredReads.withLock { $0.append(excluded == nil) }
        while ignoredHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        return Array(ignoredList.withLock { $0 }.prefix(limit))
    }

    func read(_ file: URL) async throws -> Data {
        guard let data = contents.withLock({ $0[file.path(percentEncoded: false)] }) else {
            throw ProjectFilesError.failed("missing")
        }
        return data
    }

    /// Time each write waits before it compares, so overlapping saves would interleave.
    let writeDelay = Mutex<Duration>(.zero)
    /// While true, writes wait: a slow disk that answers when the test says so.
    let writesHeld = Mutex<Bool>(false)
    let writes = Mutex<Int>(0)
    let failWrites = Mutex(false)

    func remove(_ url: URL) {
        contents.withLock { _ = $0.removeValue(forKey: url.path(percentEncoded: false)) }
    }

    func putData(_ url: URL, _ data: Data) {
        contents.withLock { $0[url.path(percentEncoded: false)] = data }
    }

    /// Sizes reported instead of the bytes held, by absolute path.
    let reportedSizes = Mutex<[String: Int]>([:])
    /// Snapshots that came back with bytes.
    let bytesRead = Mutex(0)

    func size(of file: URL) async throws -> Int? {
        let path = file.path(percentEncoded: false)
        if let size = reportedSizes.withLock({ $0[path] }) { return size }
        return contents.withLock { $0[path]?.count }
    }

    /// When files last changed, by absolute path; a file without an entry changed long ago.
    let modificationDates = Mutex<[String: Date]>([:])

    func modificationDate(of file: URL) async throws -> Date? {
        let path = file.path(percentEncoded: false)
        guard contents.withLock({ $0[path] != nil }) else { return nil }
        return modificationDates.withLock { $0[path] } ?? .distantPast
    }

    /// While true, reads fail as on a server that does not answer.
    let failsSnapshots = Mutex(false)

    func snapshot(_ file: URL, readingAtMost limit: Int) async throws -> DiskSnapshot {
        if failsSnapshots.withLock({ $0 }) { throw HostError.offline }
        let path = file.path(percentEncoded: false)
        if let size = reportedSizes.withLock({ $0[path] }), size > limit { return .tooLarge(bytes: size) }
        guard let data = contents.withLock({ $0[path] }) else { return .missing }
        bytesRead.withLock { $0 += 1 }
        return .bytes(data)
    }

    func write(_ data: Data, to file: URL, ifUnchangedFrom expected: DiskSnapshot) async throws -> WriteOutcome {
        writeTargets.withLock { $0.append(file.path(percentEncoded: false)) }
        let delay = writeDelay.withLock { $0 }
        if delay > .zero { try await Task.sleep(for: delay) }
        while writesHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        if failWrites.withLock({ $0 }) { throw ProjectFilesError.failed("disk full") }
        let path = file.path(percentEncoded: false)
        return contents.withLock { files in
            let current = files[path].map(DiskSnapshot.bytes) ?? .missing
            guard current == expected else { return .changed(current) }
            files[path] = data
            writes.withLock { $0 += 1 }
            return .written
        }
    }

    /// What every creation of a file fails with; `nil` lets them go through.
    let failCreates = Mutex<ProjectFilesError?>(nil)

    func createFile(_ file: URL) async throws {
        if let failure = failCreates.withLock({ $0 }) { throw failure }
        let path = file.path(percentEncoded: false)
        try contents.withLock {
            guard $0[path] == nil else { throw ProjectFilesError.alreadyExists(file.lastPathComponent) }
            $0[path] = Data()
        }
    }

    /// What every move fails with; `nil` lets them go through.
    let failMoves = Mutex<ProjectFilesError?>(nil)
    /// While true, a move does its part on disk and waits before it returns, as a slow disk.
    let movesHeld = Mutex(false)
    /// Moves that did their part on disk, the refused ones too.
    let moves = Mutex(0)
    /// The files each write was asked for, in order, before it waits or compares.
    let writeTargets = Mutex<[String]>([])

    func move(_ source: URL, to destination: URL) async throws {
        if let failure = failMoves.withLock({ $0 }) {
            moves.withLock { $0 += 1 }
            while movesHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
            throw failure
        }
        let from = source.path(percentEncoded: false)
        let to = destination.path(percentEncoded: false)
        try contents.withLock { files in
            let isTaken = files[to] != nil || files.keys.contains { $0.hasPrefix(to + "/") }
            if isTaken, from.lowercased() != to.lowercased() {
                throw ProjectFilesError.alreadyExists(destination.lastPathComponent)
            }
            for key in Array(files.keys) where key == from || key.hasPrefix(from + "/") {
                files[to + key.dropFirst(from.count)] = files.removeValue(forKey: key)
            }
        }
        modificationDates.withLock { dates in
            for key in Array(dates.keys) where key == from || key.hasPrefix(from + "/") {
                dates[to + key.dropFirst(from.count)] = dates.removeValue(forKey: key)
            }
        }
        moves.withLock { $0 += 1 }
        while movesHeld.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
    }

    func trash(_ item: URL) async throws {
        let path = item.path(percentEncoded: false)
        trashed.withLock { $0.append(path) }
        contents.withLock { _ = $0.removeValue(forKey: path) }
    }

    /// What a search finds and how long it takes, by the folder it is narrowed to; "" is the whole copy.
    let searches = Mutex<[String: (delay: Duration, lines: [GrepLine])]>([:])

    /// The patterns of the searches that started, and of those cancelled before they answered.
    let searched = Mutex<(started: [String], cancelled: [String])>(([], []))

    /// What the second pass, of the files git ignores, finds and how long it takes, by folder as ``searches``.
    let ignoredSearches = Mutex<[String: (delay: Duration, lines: [GrepLine])]>([:])

    func search(_ request: TextSearchRequest, in root: URL, isRepository: Bool, limit: Int) async throws -> [GrepLine] {
        let folder = request.folder ?? ""
        let found =
            request.pass == .ignored
            ? ignoredSearches.withLock { $0[folder] } : searches.withLock { $0[folder] }
        guard let answer = found else { return [] }
        searched.withLock { $0.started.append(request.pattern) }
        do {
            if answer.delay > .zero { try await Task.sleep(for: answer.delay) }
        } catch {
            searched.withLock { $0.cancelled.append(request.pattern) }
            throw error
        }
        return answer.lines
    }
}

/// No language server for any file.
struct NoLanguageServers: LanguageServerProvider {
    var events: AsyncStream<LanguageServerEvent> { AsyncStream { _ in } }
    func language(forFile path: String, firstLine: String) async -> String? { nil }
    func availability(forFile path: String, in copy: String, firstLine: String) async -> LanguageServerAvailability {
        .unsupported
    }
    func session(forFile path: String, in copy: String, firstLine: String) async throws -> any LanguageServerSession {
        throw LSPError.noServer("none")
    }
    func runningSession(forFile path: String, in copy: String, firstLine: String) async -> (any LanguageServerSession)?
    { nil }
    func markUsed(_ key: LanguageServerKey) async {}
    func stopAll() async {}
    func stopServers(in copy: String) async {}
}

@MainActor
@Suite("Files store")
struct FilesStoreTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore() async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        // A busy machine must not cut a search short: the tests are about what it finds.
        store.search.timeLimit = .seconds(600)
        return (store, project)
    }

    private func url(_ project: ProjectStore, _ path: String) -> URL {
        project.main.path.appending(path: path)
    }

    @Test("Opening a file loads it in a tab of the strip, in Workspaces; ⌘S writes the edit and the tab is saved")
    func openAndSave() async {
        let (store, project) = await makeStore()
        project.viewState.show(.sessions)
        files.put(url(project, "a.py"), "one\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(project.viewState.mode == .workspaces)
        #expect(project.activeTabID == document.id && project.activeTab?.isFile == true)
        #expect(!project.viewState.isFilesPanelShown)
        #expect(await eventually { document.content == .text })
        #expect(document.replacement?.text == "one\n")
        store.edited(document, text: "two\n")
        #expect(document.isDirty && document.saveState == .unsaved)
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == "two\n")
        #expect(!document.isDirty && document.saveState == .saved)
    }

    @Test("A status that fails keeps the tree's colours")
    func failedStatusKeepsMarks() async {
        let (store, project) = await makeStore()
        files.put(url(project, "f0"), "x\n")
        await store.refresh(project.main.path)
        #expect(store.listings[project.main.path]?.marks["f0"] == .modified)
        harness.git.failsStatus.withLock { $0 = true }
        await store.refresh(project.main.path)
        #expect(store.listings[project.main.path]?.marks["f0"] == .modified)
    }

    @Test("A file too large to edit is not read: its size alone says so")
    func tooLargeIsNotRead() async {
        let (store, project) = await makeStore()
        let file = url(project, "dump.sql")
        files.put(file, "x\n")
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 4 << 30 }
        let document = store.open("dump.sql", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        guard case .unreadable(let reason) = document.content else {
            Issue.record("the file was opened")
            return
        }
        #expect(reason.hasPrefix("dump.sql is too large to edit"))
        #expect(files.bytesRead.withLock { $0 } == 0)
    }

    @Test("An open file grown too large raises the banner once, by its size, without its bytes")
    func grownTooLarge() async {
        let (store, project) = await makeStore()
        let file = url(project, "dump.sql")
        files.put(file, "x\n")
        let document = store.open("dump.sql", in: project.main.path)
        #expect(await eventually { document.content == .text })
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 4 << 30 }
        let reads = files.bytesRead.withLock { $0 }
        await store.checkDisk(document)
        let conflict = document.conflict
        #expect(conflict?.snapshot == .tooLarge(bytes: 4 << 30))
        #expect(conflict?.kind.isUnreadable == true)
        await store.checkDisk(document)
        #expect(document.conflict == conflict)
        #expect(files.bytesRead.withLock { $0 } == reads)
        #expect(conflict?.canKeepMine == false)
        await store.keepMyVersion(document)
        #expect(files.writes.withLock { $0 } == 0)
    }

    @Test("A change on disk reloads a clean tab and raises the banner over unsaved edits")
    func externalChange() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "base\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        files.put(url(project, "a.py"), "agent\n")
        await store.checkDisk(document)
        #expect(document.buffer == "agent\n" && document.conflict == nil)
        store.edited(document, text: "mine\n")
        files.put(url(project, "a.py"), "agent again\n")
        await store.checkDisk(document)
        #expect(document.conflict?.text == "agent again\n")
        // Saving is paused: the agent's version stays on disk.
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == "agent again\n")
        await store.keepMyVersion(document)
        #expect(await eventually { files.text(url(project, "a.py")) == "mine\n" })
        #expect(document.conflict == nil)
    }

    @Test("Saving over an unseen change on disk raises the banner instead of overwriting")
    func saveChecksDisk() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "base\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        store.edited(document, text: "mine\n")
        files.put(url(project, "a.py"), "agent\n")
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == "agent\n")
        #expect(document.conflict?.text == "agent\n")
        store.takeDiskVersion(document)
        #expect(document.buffer == "agent\n" && !document.isDirty && document.conflict == nil)
    }

    /// A tab at the banner, the store it is in and its file.
    private struct Conflicted {
        var store: FilesStore
        var document: EditorDocument
        var file: URL
    }

    /// A tab with your edit in `a.py` and the agent's on disk, at the banner.
    private func conflicted() async -> Conflicted {
        let (store, project) = await makeStore()
        let file = url(project, "a.py")
        files.put(file, "a\nb\nc\nd\n")
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        store.edited(document, text: "a\nB mine\nc\nd\n")
        files.put(file, "A\nB agent\nc\nd\n")
        await store.checkDisk(document)
        #expect(document.conflict?.text == "A\nB agent\nc\nd\n")
        return Conflicted(store: store, document: document, file: file)
    }

    @Test("Show difference opens Merge… on the three versions; Apply writes the Result and the banner goes")
    func diskMergeApplies() async throws {
        let tab = await conflicted()
        let (store, document, file) = (tab.store, tab.document, tab.file)
        let merge = try #require(store.openDiskMerge(document))
        #expect(merge.base == "a\nb\nc\nd\n" && merge.mine == "a\nB mine\nc\nd\n")
        #expect(merge.theirs == "A\nB agent\nc\nd\n")
        #expect(document.diskMerge == merge)
        #expect(store.openDiskMerge(document) == nil)
        #expect(store.unsavedTabs.contains { $0 === document })
        await store.applyDiskMerge(document, merge, text: "A\nB mine\nc\nd\n")
        #expect(files.text(file) == "A\nB mine\nc\nd\n")
        #expect(document.buffer == "A\nB mine\nc\nd\n")
        #expect(document.diskMerge == nil && document.conflict == nil)
        #expect(!document.isDirty && document.saveState == .saved)
    }

    @Test("Cancel closes Merge…: the banner and your text stay, nothing is written")
    func diskMergeCancels() async throws {
        let tab = await conflicted()
        let (store, document, file) = (tab.store, tab.document, tab.file)
        let merge = try #require(store.openDiskMerge(document))
        let writes = files.writes.withLock { $0 }
        store.cancelDiskMerge(document)
        #expect(document.diskMerge == nil)
        #expect(document.conflict?.text == "A\nB agent\nc\nd\n")
        #expect(document.buffer == "a\nB mine\nc\nd\n" && document.isDirty)
        #expect(files.text(file) == "A\nB agent\nc\nd\n")
        // An Apply after Cancel is not Merge…'s any more.
        await store.applyDiskMerge(document, merge, text: "x\n")
        #expect(document.buffer == "a\nB mine\nc\nd\n")
        #expect(files.writes.withLock { $0 } == writes)
    }

    @Test("The agent writes again while Merge… is open: Apply keeps its write, the Result waits in the tab")
    func diskMergeKeepsNewerWrite() async throws {
        let tab = await conflicted()
        let (store, document, file) = (tab.store, tab.document, tab.file)
        let merge = try #require(store.openDiskMerge(document))
        files.put(file, "A\nB agent again\nc\nd\n")
        await store.checkDisk(document)
        #expect(document.diskMerge == merge)
        #expect(document.conflict?.text == "A\nB agent again\nc\nd\n")
        await store.applyDiskMerge(document, merge, text: "A\nB mine\nc\nd\n")
        #expect(files.text(file) == "A\nB agent again\nc\nd\n")
        #expect(document.buffer == "A\nB mine\nc\nd\n" && document.isDirty)
        #expect(document.diskMerge == nil)
        #expect(document.conflict?.text == "A\nB agent again\nc\nd\n")
        // The next Merge… compares the Result with the newer write, from the version it was made against.
        let next = try #require(store.openDiskMerge(document))
        #expect(next.base == "A\nB agent\nc\nd\n" && next.mine == "A\nB mine\nc\nd\n")
        #expect(next.theirs == "A\nB agent again\nc\nd\n")
    }

    @Test("Accept Left on a tab without edits whose write meets a newer one leaves edits the tab cannot close over")
    func diskMergeAcceptLeftStaysUnsaved() async throws {
        let tab = await conflicted()
        let (store, document, file) = (tab.store, tab.document, tab.file)
        // Your edit undone at the banner: nothing of yours is unsaved any more.
        store.edited(document, text: "a\nb\nc\nd\n")
        #expect(!document.isDirty)
        let merge = try #require(store.openDiskMerge(document))
        files.put(file, "A\nB agent again\nc\nd\n")
        await store.applyDiskMerge(document, merge, text: merge.mine)
        #expect(files.text(file) == "A\nB agent again\nc\nd\n")
        #expect(document.buffer == "a\nb\nc\nd\n" && document.isDirty)
        store.closeTab(document)
        #expect(store.tabs.contains { $0 === document })
    }

    @Test("While Merge… is open, a save writes nothing, also once the disk holds the last saved bytes again")
    func diskMergeBlocksSave() async throws {
        let tab = await conflicted()
        let (store, document, file) = (tab.store, tab.document, tab.file)
        _ = try #require(store.openDiskMerge(document))
        files.put(file, "a\nb\nc\nd\n")
        await store.checkDisk(document)
        let writes = files.writes.withLock { $0 }
        await store.save(document)
        #expect(files.writes.withLock { $0 } == writes)
        #expect(files.text(file) == "a\nb\nc\nd\n")
        #expect(document.diskMerge != nil)
        store.closeTab(document)
        #expect(store.tabs.contains { $0 === document })
    }

    @Test("Rename moves the file and its tab; Delete asks, trashes and closes the tab")
    func treeActions() async {
        let (store, project) = await makeStore()
        files.put(url(project, "dir/a.py"), "x\n")
        let document = store.open("dir/a.py", in: project.main.path)
        #expect(await eventually { document.content == .text })
        await store.rename("dir/a.py", to: "b.py")
        #expect(document.path == "dir/b.py")
        #expect(files.text(url(project, "dir/b.py")) == "x\n")
        let row = FileTreeRow(id: "dir/b.py", name: "b.py", depth: 1, isFolder: false, isExpanded: false, mark: nil)
        store.requestDelete(row)
        #expect(store.deleteRequest?.closesTabs == true)
        await store.answerDelete(true)
        #expect(files.trashed.withLock { $0 } == [url(project, "dir/b.py").path(percentEncoded: false)])
        #expect(store.tabs.isEmpty)
    }

    @Test("Rename in a folder that can't be read moves nothing and says why")
    func renameInUnreadableFolder() async {
        let (store, project) = await makeStore()
        files.put(url(project, "dir/a.py"), "x\n")
        files.unreadable.withLock { $0 = [url(project, "dir").path(percentEncoded: false)] }
        await store.rename("dir/a.py", to: "b.py")
        #expect(files.text(url(project, "dir/a.py")) == "x\n")
        #expect(files.text(url(project, "dir/b.py")) == nil)
        let title: String? = if case .failure(let title, _)? = project.notice { title } else { nil }
        #expect(title == "Could not rename a.py")
    }

    @Test("A folder knows its files and first change; Delete… counts the files inside")
    func folderContents() async {
        let (store, project) = await makeStore()
        let copy = project.main.path
        var listing = FilesStore.Listing()
        listing.files = ["src/b.py", "src/a.py", "src/sub/c.py", "srcx/d.py", "e.py"]
        listing.marks = ["src/sub/c.py": .modified, "src/b.py": .untracked, "e.py": .modified, "src/z.py": .ignored]
        listing.isLoaded = true
        store.treeListings.listings[copy] = listing
        #expect(store.files(in: "src") == ["src/a.py", "src/b.py", "src/sub/c.py"])
        #expect(store.firstChange(in: "src") == "src/b.py")
        #expect(store.firstChange(in: "srcx") == nil)
        let folder = FileTreeRow(id: "src/", name: "src", depth: 0, isFolder: true, isExpanded: false, mark: nil)
        store.requestDelete(folder)
        #expect(store.deleteRequest?.fileCount == 3)
        #expect(store.deleteRequest?.isFolder == true)
    }

    /// Puts files on the fake disk and lists the project's copy, as opening Files does.
    private func onDisk(_ paths: [String], _ store: FilesStore, _ project: ProjectStore) async {
        for path in paths { files.put(url(project, path), "x\n") }
        await store.refresh(project.main.path)
    }

    @Test("Project starts with every folder closed; revealing a file opens its folders and survives Changes")
    func collapsedByDefault() async {
        let (store, project) = await makeStore()
        await onDisk(["src/app/a.py", "src/c.py", "z.py"], store, project)
        #expect(store.rows.map(\.id) == ["src/", "z.py"])
        store.expandParents(of: "src/app/a.py")
        #expect(
            await eventually { store.rows.map(\.id) == ["src/", "src/app/", "src/app/a.py", "src/c.py", "z.py"] }
        )
        store.filter = .changes
        store.filter = .project
        #expect(store.rows.count == 5)
    }

    @Test("Showing a tab opens the folders above its file while the Files panel is shown")
    func activeExpandsParents() async {
        let (store, project) = await makeStore()
        project.viewState.isFilesPanelShown = true
        await onDisk(["src/app/a.py", "src/c.py", "z.py"], store, project)
        #expect(store.rows.map(\.id) == ["src/", "z.py"])
        store.open("src/app/a.py", in: project.main.path)
        #expect(
            await eventually { store.rows.map(\.id) == ["src/", "src/app/", "src/app/a.py", "src/c.py", "z.py"] }
        )
    }

    @Test("Showing the active file's copy again opens the folders above it")
    func copyExpandsActiveParents() async {
        let (store, project) = await makeStore()
        project.viewState.isFilesPanelShown = true
        let other = project.main.path.appending(path: "other-copy")
        await onDisk(["src/app/a.py", "z.py"], store, project)
        store.open("src/app/a.py", in: project.main.path)
        store.showCopy(other)
        store.expanded[project.main.path] = []
        store.showCopy(project.main.path)
        #expect(await eventually { store.rows.map(\.id).contains("src/app/a.py") })
    }

    @Test("Opening the shown tab again with Open file opens the folders closed since and asks the tree to scroll")
    func reopenShownTabExpandsParents() async {
        let (store, project) = await makeStore()
        project.viewState.isFilesPanelShown = true
        await onDisk(["docs/faq/overview.md", "docs/intro.md", "z.py"], store, project)
        store.open("docs/faq/overview.md", in: project.main.path)
        #expect(await eventually { store.rows.count == 5 })
        store.collapseAll()
        store.treeReveal = nil
        #expect(store.rows.map(\.id) == ["docs/", "z.py"])
        store.open("docs/faq/overview.md", in: project.main.path)
        #expect(store.rows.map(\.id) == ["docs/", "docs/faq/", "docs/faq/overview.md", "docs/intro.md", "z.py"])
        #expect(store.treeReveal?.path == "docs/faq/overview.md")
        #expect(store.treeReveal?.copy == project.main.path)
    }

    @Test("Opening a file of a copy not listed yet asks the tree to scroll to it in that copy")
    func openUnlistedCopyRequestsReveal() async {
        let (store, project) = await makeStore()
        project.viewState.isFilesPanelShown = true
        let other = project.main.path.appending(path: "other-copy", directoryHint: .isDirectory)
        store.open("README.md", in: project.main.path)
        let first = store.treeReveal
        store.open("docs/faq/overview.md", in: other)
        #expect(store.copyPath == other)
        #expect(store.expanded[other] == ["docs", "docs/faq"])
        #expect(store.treeReveal?.copy == other)
        #expect(store.treeReveal?.path == "docs/faq/overview.md")
        #expect(store.treeReveal != first)
    }

    @Test("Open file's folder counts as listed once git's list, the folders above it and its own are read")
    func folderRevealListedOnceRead() async throws {
        let (store, project) = await makeStore()
        let main = project.main.path
        #expect(!store.hasListed(TreeReveal(copy: main, path: "src", isFolder: true)))
        await onDisk(["src/app/a.py", "z.py"], store, project)
        store.revealFolder("src/app", in: main)
        let reveal = try #require(store.treeReveal)
        #expect(!store.hasListed(reveal))
        #expect(await eventually { store.hasListed(reveal) })
        #expect(store.rows.contains { $0.id == "src/app/" })
        store.revealFolder("gone", in: main)
        let gone = try #require(store.treeReveal)
        #expect(await eventually { store.hasListed(gone) })
        #expect(!store.rows.contains { $0.id == "gone/" })
    }

    @Test("A file opened while the Files panel is hidden leaves the tree as it was and does not show the panel")
    func hiddenPanelKeepsTree() async {
        let (store, project) = await makeStore()
        await onDisk(["src/app/a.py", "z.py"], store, project)
        store.open("src/app/a.py", in: project.main.path)
        #expect(!project.viewState.isFilesPanelShown)
        #expect(store.treeReveal == nil)
        #expect(store.rows.map(\.id) == ["src/", "z.py"])
    }

    @Test("A file opens as a tab at the end of the strip, once; the tree follows the copy of the tab in front")
    func fileTabsInStrip() async {
        let (store, project) = await makeStore()
        for name in ["a.py", "b.py"] { files.put(url(project, name), "\(name)\n") }
        let shell = project.tabState.newTab(.shell)
        let first = store.open("a.py", in: project.main.path)
        let second = store.open("b.py", in: project.main.path)
        #expect(project.openTabs.map(\.id) == [shell.id, first.id, second.id])
        #expect(project.openTabs.dropFirst().allSatisfy { $0.isFile })
        #expect(project.tabState.title(of: project.openTabs[1]) == "a.py")
        store.open("a.py", in: project.main.path)
        #expect(project.openTabs.count == 3)
        #expect(project.activeTabID == first.id && store.active === first)
        project.tabState.activate(shell)
        #expect(store.active == nil)
        let other = project.main.path.appending(path: "other-copy", directoryHint: .isDirectory)
        let third = store.open("c.py", in: other)
        #expect(store.copyPath == other && project.activeTab?.workspacePath == other)
        project.tabState.activate(shell)
        #expect(store.copyPath == project.main.path)
        // × and ⌘W on the strip close the file's tab through the editor, which saves first.
        project.tabState.activate(project.openTabs[2])
        project.tabState.requestClose(project.openTabs[2])
        #expect(await eventually { !store.tabs.contains { $0 === second } })
        #expect(!project.tabs.contains { $0.id == second.id })
        #expect(project.tabs.contains { $0.id == third.id })
    }

    @Test("Keys move through the Files rows: ← steps out to the folder, → into it")
    func treeKeys() async {
        let (store, project) = await makeStore()
        store.expanded[project.main.path] = ["src", "src/app"]
        await onDisk(["src/app/a.py", "src/app/b.py", "src/c.py", "z.py"], store, project)
        let rows = store.rows
        #expect(rows.map(\.id) == ["src/", "src/app/", "src/app/a.py", "src/app/b.py", "src/c.py", "z.py"])
        let nodes = rows.map(\.node)
        let index = { (id: String) in rows.firstIndex { $0.id == id } }
        let file = index("src/app/b.py")
        #expect(TreeNavigation.step(.left, from: file, in: nodes) == index("src/app/").map(TreeStep.move))
        #expect(TreeNavigation.step(.left, from: index("src/"), in: nodes) == index("src/").map(TreeStep.collapse))
        #expect(
            TreeNavigation.step(.right, from: index("src/app/"), in: nodes) == index("src/app/a.py").map(TreeStep.move)
        )
        #expect(TreeNavigation.step(.down, from: index("src/c.py"), in: nodes) == index("z.py").map(TreeStep.move))
    }

    @Test("Closing tabs picks the neighbour")
    func tabs() async {
        let (store, project) = await makeStore()
        for name in ["a.py", "b.py", "c.py"] { files.put(url(project, name), "\(name)\n") }
        store.open("a.py", in: project.main.path)
        let second = store.open("b.py", in: project.main.path)
        store.open("c.py", in: project.main.path)
        store.activate(second)
        store.closeActiveTab()
        #expect(store.tabs.map(\.path) == ["a.py", "c.py"])
        #expect(store.active?.path == "c.py")
    }

    // MARK: - Data safety

    // swiftlint:disable:next large_tuple
    private func openLoaded(_ name: String, _ text: String) async -> (FilesStore, ProjectStore, EditorDocument) {
        let (store, project) = await makeStore()
        files.put(url(project, name), text)
        let document = store.open(name, in: project.main.path)
        _ = await eventually { document.content == .text }
        return (store, project, document)
    }

    @Test("Overlapping saves run one after another: the newest text ends on disk, no false banner")
    func serializedSaves() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        files.writeDelay.withLock { $0 = .milliseconds(50) }
        store.edited(document, text: "first\n")
        let early = Task { await store.save(document) }
        try? await Task.sleep(for: .milliseconds(10))
        store.edited(document, text: "second\n")
        let late = Task { await store.save(document) }
        let check = Task { await store.checkDisk(document) }
        await early.value
        await late.value
        await check.value
        #expect(files.text(url(project, "a.py")) == "second\n")
        #expect(document.conflict == nil)
        #expect(!document.isDirty && document.saveState == .saved)
    }

    @Test("A disk check queued behind a save sees the app's own write and does not reload")
    func ownWriteIsNotAChange() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        files.writeDelay.withLock { $0 = .milliseconds(30) }
        store.edited(document, text: "typed\n")
        async let saved: Void = store.save(document)
        async let checked: Void = store.checkDisk(document)
        _ = await (saved, checked)
        #expect(document.buffer == "typed\n" && document.conflict == nil)
        #expect(files.text(url(project, "a.py")) == "typed\n")
    }

    @Test("A file the agent deleted is not written back by a save; the banner says it is gone")
    func deletedIsNotResurrected() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        store.edited(document, text: "mine\n")
        files.remove(url(project, "a.py"))
        await store.save(document)
        #expect(files.text(url(project, "a.py")) == nil)
        #expect(document.conflict?.kind == .deleted)
        // Keep mine is the explicit way back.
        await store.keepMyVersion(document)
        #expect(files.text(url(project, "a.py")) == "mine\n")
        #expect(document.conflict == nil)
    }

    @Test("A clean tab whose file the agent deleted has nothing to save and closes without asking")
    func cleanDeletedIsNotUnsaved() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        files.remove(url(project, "a.py"))
        await store.checkDisk(document)
        #expect(document.conflict?.kind == .deleted)
        #expect(!document.isDirty && store.unsavedTabs.isEmpty)
        store.closeTab(document)
        #expect(store.tabs.isEmpty)
        #expect(files.text(url(project, "a.py")) == nil)
    }

    @Test("A dirty tab whose file the agent deleted is still unsaved and stays open on close")
    func dirtyDeletedIsUnsaved() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        store.edited(document, text: "mine\n")
        files.remove(url(project, "a.py"))
        await store.checkDisk(document)
        #expect(document.conflict?.kind == .deleted)
        #expect(store.unsavedTabs.contains { $0 === document })
        store.closeTab(document)
        #expect(store.tabs.contains { $0 === document })
    }

    @Test("A clean tab the agent changed reloads and has nothing to save")
    func cleanChangedReloads() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        files.put(url(project, "a.py"), "agent\n")
        await store.checkDisk(document)
        #expect(document.buffer == "agent\n" && document.conflict == nil)
        #expect(store.unsavedTabs.isEmpty)
    }

    @Test("A file that turned binary is not overwritten; a clean tab is not reloaded with garbage")
    func unreadableIsNotOverwritten() async throws {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        let binary = Data([0x89, 0x50, 0x00, 0x01])
        files.putData(url(project, "a.py"), binary)
        await store.checkDisk(document)
        guard case .unreadable? = document.conflict?.kind else {
            Issue.record("expected an unreadable banner")
            return
        }
        #expect(document.buffer == "base\n")
        store.edited(document, text: "mine\n")
        await store.save(document)
        #expect(try await files.snapshot(url(project, "a.py"), readingAtMost: .max) == .bytes(binary))
    }

    @Test("Closing a dirty tab saves first; a tab at the banner or with a failed save stays open")
    func closingSavesFirst() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        store.edited(document, text: "mine\n")
        store.closeTab(document)
        #expect(await eventually { store.tabs.isEmpty })
        #expect(files.text(url(project, "a.py")) == "mine\n")

        let failing = store.open("a.py", in: project.main.path)
        _ = await eventually { failing.content == .text }
        files.failWrites.withLock { $0 = true }
        store.edited(failing, text: "lost?\n")
        store.closeTab(failing)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.tabs.contains { $0 === failing })
        #expect(store.unsavedTabs.contains { $0 === failing })

        files.failWrites.withLock { $0 = false }
        files.put(url(project, "a.py"), "agent\n")
        await store.save(failing)
        #expect(failing.conflict != nil)
        store.closeTab(failing)
        #expect(store.tabs.contains { $0 === failing })
    }

    @Test("A failed save stays Save failed while typing goes on, until a write works")
    func failedSaveStays() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        files.failWrites.withLock { $0 = true }
        store.edited(document, text: "mine\n")
        await store.save(document)
        #expect(document.saveState == .failed("disk full"))
        store.edited(document, text: "mine, more\n")
        #expect(document.saveState == .failed("disk full") && document.isDirty)
        files.failWrites.withLock { $0 = false }
        await store.save(document)
        #expect(document.saveState == .saved && !document.isDirty)
        #expect(files.text(url(project, "a.py")) == "mine, more\n")
    }

    @Test("Saving… shows only when a write runs longer than half a second")
    func savingAfterDelay() async {
        let (store, _, document) = await openLoaded("a.py", "base\n")
        // A quick write is quick only against the delay: a loaded run can take half a second for it.
        store.savingIndicatorDelay = .seconds(600)
        store.edited(document, text: "quick\n")
        let quick = Task { await store.save(document) }
        var states: Set<EditorDocument.SaveState> = []
        while document.saveState != .saved {
            states.insert(document.saveState)
            try? await Task.sleep(for: .milliseconds(10))
        }
        await quick.value
        #expect(!states.contains(.saving))

        // The disk answers only when told: Saving… must come, and not before the delay.
        store.savingIndicatorDelay = .milliseconds(500)
        files.writesHeld.withLock { $0 = true }
        store.edited(document, text: "slow\n")
        let started = ContinuousClock.now
        let slow = Task { await store.save(document) }
        #expect(await eventually { document.saveState == .saving })
        #expect(ContinuousClock.now - started >= store.savingIndicatorDelay)
        files.writesHeld.withLock { $0 = false }
        await slow.value
        #expect(document.saveState == .saved)
    }

    @Test("Don't save closes the unsaved tabs without writing; a later save has nothing to write")
    func discard() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        store.edited(document, text: "unsaved\n")
        store.discardUnsaved()
        #expect(store.tabs.isEmpty)
        await store.saveAll()
        #expect(files.text(url(project, "a.py")) == "base\n")
    }

    @Test("Keep mine writes with the line endings the agent's version has")
    func keepMineTakesDiskFormat() async {
        let (store, project, document) = await openLoaded("a.py", "one\ntwo\n")
        store.edited(document, text: "one\nmine\n")
        files.put(url(project, "a.py"), "one\r\nagent\r\n")
        await store.checkDisk(document)
        await store.keepMyVersion(document)
        #expect(files.text(url(project, "a.py")) == "one\r\nmine\r\n")
    }

    @Test("A slow search that started first does not replace the hits of a later one in another scope")
    func newestSearchWins() async {
        let (store, _) = await makeStore()
        files.searches.withLock {
            $0["slow"] = (.milliseconds(300), [GrepLine(path: "slow/a.py", line: 1, text: "order")])
            $0[""] = (.zero, [GrepLine(path: "b.py", line: 2, text: "order")])
        }
        let search = store.search
        search.query = TextQuery("order")
        search.scope = .folder("slow")
        let slow = Task { await search.run() }
        #expect(await eventually { search.isSearching })
        search.scope = .project
        await search.run()
        #expect(search.hits.map(\.path) == ["b.py"])
        #expect(!search.isSearching)
        await slow.value
        #expect(search.hits.map(\.path) == ["b.py"])
        #expect(!search.isSearching)
    }

    @Test("A keystroke cancels the search still running for the text before it, and closing cancels the last")
    func typingCancelsTheSearchBefore() async {
        let (store, _) = await makeStore()
        files.searches.withLock { $0[""] = (.seconds(600), [GrepLine(path: "b.py", line: 2, text: "order")]) }
        let search = store.search
        search.query = TextQuery("ord")
        search.schedule()
        #expect(await eventually { files.searched.withLock { $0.started } == ["ord"] })
        search.query = TextQuery("orde")
        search.schedule()
        #expect(await eventually { files.searched.withLock { $0.cancelled } == ["ord"] })
        #expect(await eventually { files.searched.withLock { $0.started } == ["ord", "orde"] })
        search.cancel()
        #expect(await eventually { files.searched.withLock { $0.cancelled } == ["ord", "orde"] })
        #expect(await eventually { !search.isSearching })
        #expect(search.hits.isEmpty)
    }

    @Test("Find in files shows the files git knows first, then adds the ignored ones' matches under them")
    func ignoredFilesSecond() async {
        let (store, _) = await makeStore()
        files.searches.withLock {
            $0[""] = (
                .zero,
                [
                    GrepLine(path: "b.py", line: 2, text: "order"),
                    GrepLine(path: "composer.lock", line: 1, text: "order"),
                ]
            )
        }
        files.ignoredSearches.withLock {
            $0[""] = (
                .milliseconds(300),
                [GrepLine(path: "b.py", line: 2, text: "order"), GrepLine(path: ".env", line: 7, text: "order=1")]
            )
        }
        let search = store.search
        search.query = TextQuery("order")
        let running = Task { await search.run() }
        #expect(await eventually { search.pass == .ignored })
        #expect(search.isSearching)
        #expect(search.hits.map(\.path) == ["b.py", "composer.lock"])
        #expect(search.searchedQuery == TextQuery("order"))
        await running.value
        // The ignored file goes last, after "Other files"; the file the first pass found is not read again.
        #expect(search.hits.map(\.path) == ["b.py", "composer.lock", ".env"])
        #expect(search.hits.last?.isIgnored == true)
        #expect(search.otherFilesStart == 1)
        #expect(search.appendedStart == 2)
        #expect(search.fileCount == 3)
        #expect(search.pass == nil)
        #expect(!search.isSearching)
    }

    @Test("A search that runs on without hits says so after a moment, and stops saying it when it ends")
    func slowSearchSaysLoading() async {
        let (store, _) = await makeStore()
        files.searches.withLock { $0[""] = (.milliseconds(600), [GrepLine(path: "b.py", line: 2, text: "order")]) }
        let search = store.search
        search.query = TextQuery("order")
        let running = Task { await search.run() }
        #expect(await eventually { search.showsLoading })
        await running.value
        #expect(!search.showsLoading)
        #expect(search.hits.map(\.path) == ["b.py"])
    }

    @Test("A Directory scope in a folder left out by default searches it as Include excluded does")
    func folderLeftOutByDefault() async {
        let (store, _) = await makeStore()
        let search = store.search
        #expect(!search.searchesExcluded)
        for folder in ["node_modules/ws", "vendor"] {
            search.scope = .folder(folder)
            #expect(search.searchesExcluded, "\(folder)")
        }
        for folder in ["storage", "storage/app", "app/Logs", "storage/logs", "storage/framework/views/compiled"] {
            search.scope = .folder(folder)
            #expect(!search.searchesExcluded, "\(folder)")
        }
    }

    @Test("Find in files says a broken regular expression is the reason it found nothing, until the query runs")
    func brokenRegexProblem() async {
        let (store, _) = await makeStore()
        files.searches.withLock { $0[""] = (.zero, [GrepLine(path: "b.py", line: 2, text: "(order")]) }
        let search = store.search
        search.query = TextQuery("(order", isRegex: true)
        await search.run()
        #expect(search.problem == .broken)
        #expect(search.error == nil)
        #expect(search.hits.isEmpty)
        search.query.isRegex = false
        #expect(search.searchedQuery == TextQuery("(order", isRegex: true))
        await search.run()
        #expect(search.searchedQuery == search.query)
        #expect(search.problem == nil)
        #expect(search.hits.map(\.path) == ["b.py"])
    }

    @Test("Clearing the query while a search runs ends searching")
    func clearedWhileSearching() async {
        let (store, _) = await makeStore()
        files.searches.withLock { $0[""] = (.milliseconds(300), [GrepLine(path: "b.py", line: 2, text: "order")]) }
        let search = store.search
        search.query = TextQuery("order")
        let slow = Task { await search.run() }
        #expect(await eventually { search.isSearching })
        search.query = TextQuery()
        await search.run()
        #expect(!search.isSearching)
        #expect(search.searchedQuery == TextQuery())
        await slow.value
        #expect(!search.isSearching)
        #expect(search.hits.isEmpty)
    }

    @Test("New files stay to be listed when a refresh after rewrites cancels the one listing them")
    func cancelledListingStaysPending() async throws {
        let (store, project) = await makeStore()
        let copy = project.main.path
        await store.refresh(copy)
        let lists = files.lists.withLock { $0 }
        files.put(url(project, "new.ts"), "")
        files.listsHeld.withLock { $0 = true }
        store.treeListings.scheduleRefresh(copy, .all, names: true)
        try #require(await eventually { files.lists.withLock { $0 } == lists + 1 })
        store.treeListings.scheduleRefresh(copy, .all, names: false)
        files.listsHeld.withLock { $0 = false }
        #expect(await eventually { store.listings[copy]?.files.contains("new.ts") == true })
        #expect(store.treeListings.renamedIn[copy] == nil)
    }

    @Test("The preview of a hit reads its whole file, but not a file too large to open")
    func previewSkipsLargeFiles() async throws {
        let (store, project) = await makeStore()
        files.put(url(project, "a.py"), "one\norder\nthree\n")
        files.put(url(project, "dump.log"), "order\n")
        files.reportedSizes.withLock { $0[url(project, "dump.log").path(percentEncoded: false)] = 1 << 32 }
        files.searches.withLock {
            $0[""] = (
                .zero,
                [GrepLine(path: "a.py", line: 2, text: "order"), GrepLine(path: "dump.log", line: 1, text: "order")]
            )
        }
        let search = store.search
        search.query = TextQuery("order")
        await search.run()
        let small = try #require(search.hits.first { $0.path == "a.py" })
        let large = try #require(search.hits.first { $0.path == "dump.log" })
        #expect(await search.preview(of: small) == SearchPreview(first: 1, lines: ["one", "order", "three"]))
        let before = files.bytesRead.withLock { $0 }
        let preview = await search.preview(of: large)
        #expect(preview == SearchPreview(first: 1, lines: ["order"]))
        #expect(files.bytesRead.withLock { $0 } == before)
    }

    @Test("A preview colours and lights the lines asked for, each with the file above it")
    func previewColoursLinesAsked() async {
        let preview = SearchPreview(
            first: 1,
            lines: ["<?php", "/**", " * order", " */", "$order = 1;", "echo $order;"]
        )
        let colours = await FileSearch.colours(of: preview, lines: 3...4, path: "a.php")
        #expect(colours.keys.sorted() == [3, 4])
        // The doc comment began two lines up: its middle is coloured as a comment, not as code.
        #expect(colours[3]?.isEmpty == false)
        let all = await FileSearch.colours(of: preview, lines: 1...99, path: "a.php")
        #expect(all.keys.sorted() == Array(1...6))
        #expect(all[3] == colours[3])
        let matches = await FileSearch.matches(in: preview, lines: 1...6, query: TextQuery("order"))
        let expected = [
            3: [NSRange(location: 3, length: 5)], 5: [NSRange(location: 1, length: 5)],
            6: [NSRange(location: 6, length: 5)],
        ]
        #expect(matches == expected)
        let line = SearchPreview(first: 7, lines: ["order"])
        #expect(await FileSearch.colours(of: line, lines: 7...7, path: "a.php").isEmpty)
        let lineMatches = await FileSearch.matches(in: line, lines: 1...99, query: TextQuery("order"))
        #expect(lineMatches == [7: [NSRange(location: 0, length: 5)]])
    }

    @Test("Shutdown stops watching without writing: a Don't save answer is kept")
    func shutdownDoesNotSave() async {
        let (store, project, document) = await openLoaded("a.py", "base\n")
        store.edited(document, text: "unsaved\n")
        await store.shutdown()
        #expect(files.text(url(project, "a.py")) == "base\n")
        #expect(store.unsavedTabs.count == 1)
    }
}
