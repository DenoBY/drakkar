import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The folder of requests, `automation-requests/`, read by whoever takes them.
///
/// Requests are not trusted: anything with a shell can write that folder. Whoever takes one checks it first.
package struct AutomationRequestFolder: Sendable {
    /// The most bytes of one request: a prompt fits, a flood does not.
    private static let byteLimit = 256 * 1024
    /// The most requests a pass takes up, so a flood cannot hold it up.
    private static let passLimit = 200

    /// The folder, for watching.
    let url: URL
    let log: DrakkarLog

    /// The requests of the data folder `folder`, for a part of the machine that is not its host, such as the app's
    /// start.
    package init(folder: URL, log: DrakkarLog = .silent) {
        self.init(places: AutomationPlaces(folder: folder), log: log)
    }

    init(places: AutomationPlaces, log: DrakkarLog) {
        url = places.requests
        self.log = log
    }

    /// Writes a request in one step.
    ///
    /// - Parameters:
    ///   - action: What is asked.
    ///   - now: The current moment.
    /// - Returns: The request.
    /// - Throws: `AutomationStoreError.writeFailed`.
    @discardableResult
    package func submit(_ action: AutomationRequest.Action, now: Date) throws(AutomationStoreError)
        -> AutomationRequest
    {
        let request = AutomationRequest(createdAt: now, action: action)
        let file = stored(file(of: request.id))
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw .writeFailed(path: file.url.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        try AutomationDisk.write(request, to: file)
        return request
    }

    /// Returns the requests that can be read; what cannot be one is removed for good.
    ///
    /// - Parameter wanted: Whether the caller takes up a request: the limit of a pass counts only those, so a pile of
    ///   another taker's does not hide them.
    /// - Returns: The requests wanted, oldest first.
    package func pending(where wanted: (AutomationRequest) -> Bool = { _ in true }) -> [AutomationRequest] {
        var found: [AutomationRequest] = []
        // A dot starts a write that has not finished.
        for name in AutomationDisk.names(in: url).sorted() where !name.hasPrefix(".") {
            guard let request = read(name: name), wanted(request) else { continue }
            found.append(request)
            if found.count == Self.passLimit { break }
        }
        return found.sorted { $0.createdAt < $1.createdAt }
    }

    /// Removes a request that was taken.
    ///
    /// - Returns: False when it was gone: another look took it first.
    @discardableResult
    func remove(_ request: AutomationRequest) -> Bool {
        // Moved aside first, under a dot name no pass reads, and only then unlinked: of two unlinks of one file at once
        // macOS lets both succeed, while only one rename of it does.
        let file = file(of: request.id)
        let taken = url.appending(
            path: ".\(file.lastPathComponent).\(UUID().uuidString).taken",
            directoryHint: .notDirectory
        )
        guard rename(file.path(percentEncoded: false), taken.path(percentEncoded: false)) == 0 else { return false }
        unlink(taken.path(percentEncoded: false))
        return true
    }

    private func read(name: String) -> AutomationRequest? {
        let file = url.appending(path: name, directoryHint: .notDirectory)
        let path = file.path(percentEncoded: false)
        guard let data = AutomationDisk.readRegularFile(atPath: path, limit: Self.byteLimit),
            let request = stored(file).settlingOlder(stored(file).decode(data)).content,
            name == self.file(of: request.id).lastPathComponent
        else {
            log.info("An unreadable automation request was removed")
            unlink(path)
            return nil
        }
        return request
    }

    private func file(of id: UUID) -> URL {
        url.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }

    /// A request's file, one line as `JSONEncoder` writes it.
    func stored(_ file: URL) -> VersionedFile<AutomationRequest> {
        AutomationRecordFile.at(
            file,
            versions: Versions.self,
            coding: VersionedFileCoding.compact.dates(.iso8601),
            inElementFolder: true
        )
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }
}

/// The mode file: the user's choice, read afresh at every use.
package struct AutomationModeStore: Sendable {
    let file: AutomationStateFile<AutomationModeContents>

    /// The mode of the data folder `folder`, for a part of the machine that is not its host, such as a harness.
    package init(folder: URL) {
        self.init(places: AutomationPlaces(folder: folder))
    }

    init(places: AutomationPlaces) {
        file = places.mode
    }

    /// The mode; a missing or unreadable file gives the default.
    package func read() -> AutomationRunMode {
        file.read().mode
    }

    /// Saves the mode the user chose.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    package func write(_ mode: AutomationRunMode) throws(AutomationStoreError) {
        try file.update { $0.mode = mode }
    }

    /// The Mac's clock the schedules read; `nil` before a Mac told it.
    package func timeZone() -> AutomationTimeZone? {
        file.read().timeZone
    }

    /// Keeps the Mac's clock for the schedules.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    package func write(_ zone: AutomationTimeZone) throws(AutomationStoreError) {
        try file.update { $0.timeZone = zone }
    }
}

/// Which version of each automation the user was already told changed.
///
/// The scheduler writes its own file and banners only while no window is there; the window's side writes its own and
/// tells while it is there.
struct AutomationChangeLog: Sendable {
    private let program: AutomationStateFile<AutomationChangeNotices>
    private let app: AutomationStateFile<AutomationChangeNotices>

    init(places: AutomationPlaces) {
        program = places.changeNotices
        app = places.appChangeNotices
    }

    /// Whether the window told of `hash` of the automation.
    func toldByApp(_ id: UUID, hash: String) -> Bool {
        app.read()[id] == hash
    }

    /// Whether the scheduler, which banners only while no window is there, took note of `hash` of the automation.
    func toldByProgram(_ id: UUID, hash: String) -> Bool {
        program.read()[id] == hash
    }

    /// Notes that the window told of `hash` of the automation.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func noteToldByApp(_ id: UUID, hash: String) throws(AutomationStoreError) {
        try app.update { $0[id] = hash }
    }
}

/// ``AutomationScheduleStore`` on `automation-schedule.json`, the one file the scheduler writes.
actor FileAutomationScheduleStore: AutomationScheduleStore {
    private let file: AutomationStateFile<AutomationScheduleTimes>

    init(places: AutomationPlaces) {
        file = places.schedule
    }

    func since(of id: UUID, now: Date) throws(AutomationStoreError) -> Date {
        if let since = file.read()[id].since { return since }
        try file.update { $0[id].since = now }
        return now
    }

    func recordRun(of id: UUID, at date: Date) throws(AutomationStoreError) {
        try file.update {
            $0[id].lastRun = date
            $0[id].since = date
        }
    }

    func recordMissed(of id: UUID, firing: Date) throws(AutomationStoreError) {
        try file.update { $0[id].since = firing }
    }

    func adopt(_ id: UUID, lastRun: Date?, since: Date?) throws(AutomationStoreError) {
        try file.update { $0[id] = AutomationScheduleTimes.Times(lastRun: lastRun, since: since) }
    }
}
