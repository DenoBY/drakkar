import CryptoKit
import DrakkarCore
import Foundation
import os

/// Why a flow change could not be made.
package enum FlowStoreError: Error, Sendable, Hashable {
    case noSuchFlow(String)
    case noSuchLine(flow: String, line: String)
    /// A line id that is not a valid ``FlowSlug``.
    case invalidLineID(String)
    /// A flow name that is empty after trimming.
    case emptyName
    case writeFailed(path: String, reason: String)
}

/// An earlier text of a line file, kept in the flow history.
package struct FlowLineVersion: Sendable, Hashable {
    /// The history file's name without `.md`: when the text was replaced, `yyyyMMdd-HHmmss-SSS` in UTC.
    package var stamp: String
    package var text: String

    package init(stamp: String, text: String) {
        self.stamp = stamp
        self.text = text
    }
}

/// Keeps flows as files and streams them as they change, by Drakkar or by hand.
package protocol FlowStore: Sendable {
    /// Reads every flow, creating the empty `Default` flow when there is none yet.
    func load() async -> FlowSnapshot

    /// Streams the flows every time they change, starting with the current ones.
    ///
    /// Edits made outside Drakkar come through the file watcher. The stream ends when the
    /// iteration ends.
    func snapshots() async -> AsyncStream<FlowSnapshot>

    /// Writes `line` to its file in `flow`, adding it at the end of the flow when it is new.
    ///
    /// The text it replaces goes to the line's history first.
    ///
    /// - Throws: `FlowStoreError`.
    func saveLine(_ line: FlowLine, in flow: String) async throws(FlowStoreError)

    /// Removes the line `id` from `flow`; its last text goes to the history.
    ///
    /// - Throws: `FlowStoreError`.
    func deleteLine(_ id: String, in flow: String) async throws(FlowStoreError)

    /// Creates an empty flow.
    ///
    /// - Returns: The new flow's slug, made from `name`.
    /// - Throws: `FlowStoreError`.
    func createFlow(named name: String) async throws(FlowStoreError) -> String

    /// Changes the name of `flow`; its slug stays, so projects and settings keep pointing at it.
    ///
    /// - Throws: `FlowStoreError`.
    func renameFlow(_ flow: String, to name: String) async throws(FlowStoreError)

    /// Copies `flow` with all its lines under a new name.
    ///
    /// - Returns: The copy's slug.
    /// - Throws: `FlowStoreError`.
    func duplicateFlow(_ flow: String, named name: String) async throws(FlowStoreError) -> String

    /// Removes `flow`; the text of each of its lines goes to the history.
    ///
    /// - Throws: `FlowStoreError`.
    func deleteFlow(_ flow: String) async throws(FlowStoreError)

    /// Earlier texts of line `id` in `flow`, newest first.
    func history(of id: String, in flow: String) async -> [FlowLineVersion]
}

/// `FlowStore` on `flows/` in Drakkar's Application Support folder, with history in `flow-history/`.
///
/// History lives outside `flows/` so the folder can be kept in dotfiles without it.
package actor FileFlowStore: FlowStore {
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")
    private static let watchLatency = Duration.milliseconds(200)

    /// Name of the flows folder in the Application Support folder.
    package static let folderName = "flows"
    /// Name of the history folder in the Application Support folder.
    package static let historyFolderName = "flow-history"
    /// Versions kept per line.
    package static let historyLimit = 20

    private let root: URL
    private let historyRoot: URL
    private let watcher: any FileWatcher
    private let now: @Sendable () -> Date
    private var snapshot: FlowSnapshot?
    /// SHA-256 of what this store last wrote at each `<flow>/<file>`, `nil` once it removed the file.
    private var ownWrites: [String: String?] = [:]
    private var listeners: [UUID: AsyncStream<FlowSnapshot>.Continuation] = [:]
    private var watch: Task<Void, Never>?

    /// Creates a store; nothing is read until the first `load()`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - watcher: Watches `flows/` for edits made outside Drakkar.
    ///   - now: The clock that names history files; replaced in tests.
    package init(folder: AppSupportFolder, watcher: any FileWatcher, now: @escaping @Sendable () -> Date = Date.init) {
        root = folder.url.appending(path: Self.folderName, directoryHint: .isDirectory)
        historyRoot = folder.url.appending(path: Self.historyFolderName, directoryHint: .isDirectory)
        self.watcher = watcher
        self.now = now
    }

    // MARK: - Reading

    package func load() -> FlowSnapshot {
        if let snapshot {
            return snapshot
        }
        createFirstFlowIfNeeded()
        let loaded = readAll()
        snapshot = loaded
        return loaded
    }

    package func snapshots() -> AsyncStream<FlowSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: FlowSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(load())
        startWatching()
        return stream
    }

    package func history(of id: String, in flow: String) -> [FlowLineVersion] {
        let folder = historyFolder(flow: flow, line: id)
        return historyFiles(in: folder).reversed().compactMap { file in
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return FlowLineVersion(stamp: file.deletingPathExtension().lastPathComponent, text: text)
        }
    }

    /// Every flow on disk; a file that cannot be read keeps its version from the last snapshot.
    private func readAll() -> FlowSnapshot {
        let previous = snapshot
        var flows: [Flow] = []
        var issues: [FlowIssue] = []
        for folder in visibleItems(in: root) where isDirectory(folder) {
            let slug = folder.lastPathComponent
            guard FlowSlug.isValid(slug) else {
                issues.append(FlowIssue(file: slug, message: "the folder name is not kebab-case, like my-flow"))
                continue
            }
            flows.append(readFlow(slug, in: folder, previous: previous?.flow(slug), issues: &issues))
        }
        flows.sort { ($0.name.localizedLowercase, $0.slug) < ($1.name.localizedLowercase, $1.slug) }
        return FlowSnapshot(flows: flows, issues: issues)
    }

    private func readFlow(_ slug: String, in folder: URL, previous: Flow?, issues: inout [FlowIssue]) -> Flow {
        var manifest = previous?.manifest ?? FlowManifest(name: slug)
        let manifestFile = folder.appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
        if let data = try? Data(contentsOf: manifestFile) {
            do throws(FlowFileError) {
                manifest = try FlowFile.parseManifest(data)
            } catch {
                issues.append(FlowIssue(file: "\(slug)/\(error.file)", message: error.message))
            }
        }
        var lines: [FlowLine] = []
        for file in visibleItems(in: folder) where file.pathExtension == FlowFile.lineExtension {
            let id = file.deletingPathExtension().lastPathComponent
            let path = "\(slug)/\(file.lastPathComponent)"
            guard FlowSlug.isValid(id) else {
                let suggestion = FlowFile.fileName(of: FlowSlug.make(from: id))
                issues.append(
                    FlowIssue(file: path, message: "the file name is not kebab-case; rename it to \(suggestion)")
                )
                continue
            }
            do throws(FlowFileError) {
                lines.append(try FlowFile.parseLine(try readLine(file), id: id))
            } catch {
                issues.append(FlowIssue(file: path, message: error.message))
                if let lastGood = previous?.line(id) {
                    lines.append(lastGood)
                }
            }
        }
        return Flow(slug: slug, manifest: manifest, lines: lines)
    }

    private func readLine(_ file: URL) throws(FlowFileError) -> Data {
        do {
            return try Data(contentsOf: file)
        } catch {
            throw FlowFileError(file: file.lastPathComponent, problem: .unreadable(error.localizedDescription))
        }
    }

    // MARK: - Changes

    package func saveLine(_ line: FlowLine, in flow: String) throws(FlowStoreError) {
        guard FlowSlug.isValid(line.id) else { throw .invalidLineID(line.id) }
        let current = try existingFlow(flow)
        let file = lineFile(flow: flow, line: line.id)
        let text = Data(FlowFile.serialize(line).utf8)
        if let old = try? Data(contentsOf: file), old != text {
            try keepInHistory(old, flow: flow, line: line.id)
        }
        try write(text, to: file, key: key(flow, FlowFile.fileName(of: line.id)))
        if current.line(line.id) == nil {
            var manifest = current.manifest
            manifest.lines.append(line.id)
            try writeManifest(manifest, flow: flow)
        }
        refresh()
    }

    package func deleteLine(_ id: String, in flow: String) throws(FlowStoreError) {
        let current = try existingFlow(flow)
        let file = lineFile(flow: flow, line: id)
        guard let old = try? Data(contentsOf: file) else { throw .noSuchLine(flow: flow, line: id) }
        try keepInHistory(old, flow: flow, line: id)
        try remove(file, key: key(flow, FlowFile.fileName(of: id)))
        var manifest = current.manifest
        manifest.lines.removeAll { $0 == id }
        try writeManifest(manifest, flow: flow)
        refresh()
    }

    package func createFlow(named name: String) throws(FlowStoreError) -> String {
        let name = try validName(name)
        let slug = FlowSlug.make(from: name, taken: takenSlugs(), fallback: "flow")
        try writeManifest(FlowManifest(name: name), flow: slug)
        refresh()
        return slug
    }

    package func renameFlow(_ flow: String, to name: String) throws(FlowStoreError) {
        var manifest = try existingFlow(flow).manifest
        manifest.name = try validName(name)
        try writeManifest(manifest, flow: flow)
        refresh()
    }

    package func duplicateFlow(_ flow: String, named name: String) throws(FlowStoreError) -> String {
        let source = try existingFlow(flow)
        let name = try validName(name)
        let slug = FlowSlug.make(from: name, taken: takenSlugs(), fallback: "flow")
        for line in source.lines {
            let file = lineFile(flow: slug, line: line.id)
            try write(Data(FlowFile.serialize(line).utf8), to: file, key: key(slug, FlowFile.fileName(of: line.id)))
        }
        var manifest = source.manifest
        manifest.name = name
        try writeManifest(manifest, flow: slug)
        refresh()
        return slug
    }

    package func deleteFlow(_ flow: String) throws(FlowStoreError) {
        let current = try existingFlow(flow)
        for line in current.lines {
            if let old = try? Data(contentsOf: lineFile(flow: flow, line: line.id)) {
                try keepInHistory(old, flow: flow, line: line.id)
            }
        }
        let folder = flowFolder(flow)
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
        refresh()
    }

    private func existingFlow(_ slug: String) throws(FlowStoreError) -> Flow {
        guard let flow = load().flow(slug) else { throw .noSuchFlow(slug) }
        return flow
    }

    private func validName(_ name: String) throws(FlowStoreError) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyName }
        return trimmed
    }

    /// Flow slugs in use, folders that did not load included.
    private func takenSlugs() -> Set<String> {
        Set(visibleItems(in: root).map(\.lastPathComponent)).union(load().flows.map(\.slug))
    }

    private func writeManifest(_ manifest: FlowManifest, flow: String) throws(FlowStoreError) {
        let file = flowFolder(flow).appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
        try write(FlowFile.serialize(manifest), to: file, key: key(flow, FlowFile.manifestName))
    }

    /// Reads the folder again and tells listeners when something changed.
    private func refresh() {
        let fresh = readAll()
        guard fresh != snapshot else { return }
        snapshot = fresh
        for listener in listeners.values {
            listener.yield(fresh)
        }
    }

    private func createFirstFlowIfNeeded() {
        guard !visibleItems(in: root).contains(where: isDirectory) else { return }
        do {
            try writeManifest(FlowManifest(name: Flow.firstName), flow: Flow.firstSlug)
        } catch {
            Self.log.error(
                "Cannot create the first flow: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
        }
    }

    // MARK: - Watching

    private func startWatching() {
        guard watch == nil else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let changes = watcher.changes(under: root, latency: Self.watchLatency)
        watch = Task { [weak self] in
            for await batch in changes {
                await self?.handle(batch)
            }
        }
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
        if listeners.isEmpty {
            watch?.cancel()
            watch = nil
        }
    }

    private func handle(_ batch: [FileEvent]) {
        guard batch.contains(where: isOutsideChange) else { return }
        refresh()
    }

    /// Whether `event` may change a flow: not a hidden or temporary file, not this store's own write.
    private func isOutsideChange(_ event: FileEvent) -> Bool {
        if event.flags.contains(.mustRescan) {
            return true
        }
        guard let parts = relativeParts(of: event.path) else { return true }
        if parts.contains(where: { $0.hasPrefix(".") }) || parts.last?.hasSuffix(".tmp") == true {
            return false
        }
        guard parts.count == 2, !event.flags.contains(.isDirectory) else { return true }
        let path = key(parts[0], parts[1])
        guard let expected = ownWrites[path] else { return true }
        let data = try? Data(contentsOf: root.appending(path: path, directoryHint: .notDirectory))
        return data.map(Self.hash) != expected
    }

    /// Components of `path` below the flows folder; `nil` when it is not inside it.
    private func relativeParts(of path: String) -> [String]? {
        let plain = root.path(percentEncoded: false)
        // FSEvents reports real paths, such as /private/var for /var.
        let roots = [plain, root.resolvingSymlinksInPath().path(percentEncoded: false), "/private" + plain]
        for base in roots {
            let prefix = base.hasSuffix("/") ? base : base + "/"
            if path.hasPrefix(prefix) {
                return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
            }
        }
        return nil
    }

    // MARK: - Files

    private func flowFolder(_ flow: String) -> URL {
        root.appending(path: flow, directoryHint: .isDirectory)
    }

    private func lineFile(flow: String, line: String) -> URL {
        flowFolder(flow).appending(path: FlowFile.fileName(of: line), directoryHint: .notDirectory)
    }

    private func historyFolder(flow: String, line: String) -> URL {
        historyRoot.appending(path: flow, directoryHint: .isDirectory).appending(
            path: line,
            directoryHint: .isDirectory
        )
    }

    private func key(_ flow: String, _ file: String) -> String {
        "\(flow)/\(file)"
    }

    /// Writes `data` through a hidden temporary file renamed over the target, so a reader never
    /// sees half a file; a symlinked file is written at its target.
    private func write(_ data: Data, to file: URL, key: String) throws(FlowStoreError) {
        let target = file.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let temporary = folder.appending(
            path: ".\(target.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .notDirectory
        )
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: temporary)
            guard rename(temporary.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 else {
                throw CocoaError(
                    .fileWriteUnknown,
                    userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]
                )
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw .writeFailed(path: target.path(percentEncoded: false), reason: error.localizedDescription)
        }
        ownWrites[key] = Self.hash(data)
    }

    private func remove(_ file: URL, key: String) throws(FlowStoreError) {
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        ownWrites[key] = .some(nil)
    }

    /// Saves `text` as the newest version of the line and drops versions beyond the limit.
    private func keepInHistory(_ text: Data, flow: String, line: String) throws(FlowStoreError) {
        let folder = historyFolder(flow: flow, line: line)
        var date = now()
        var file = folder.appending(path: "\(Self.stamp(date)).md", directoryHint: .notDirectory)
        // Two saves in the same millisecond still keep both, in order.
        while FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            date += 0.001
            file = folder.appending(path: "\(Self.stamp(date)).md", directoryHint: .notDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: file, options: .atomic)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        for old in historyFiles(in: folder).dropLast(Self.historyLimit) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// History files of one line, oldest first.
    private func historyFiles(in folder: URL) -> [URL] {
        visibleItems(in: folder)
            .filter { $0.pathExtension == FlowFile.lineExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func visibleItems(in folder: URL) -> [URL] {
        let items =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]))
            ?? []
        return items.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted {
            $0.lastPathComponent < $1.lastPathComponent
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// `yyyyMMdd-HHmmss-SSS` in UTC: sorts by time as text and has no `:` for Finder.
    private static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let millis = (parts.nanosecond ?? 0) / 1_000_000
        return String(
            format: "%04d%02d%02d-%02d%02d%02d-%03d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0,
            millis
        )
    }
}
