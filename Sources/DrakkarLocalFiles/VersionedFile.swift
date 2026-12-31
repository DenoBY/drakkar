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

/// A JSON data file of the app or a host, of the versions its ``DataFileVersions`` list: a newer Drakkar's file is
/// neither read nor written over, an older one is taken to the current version step by step, one older than the
/// oldest is set aside or rebuilt (``DataFileKind``), an unreadable one is told apart from a broken one, and each file
/// keeps the bytes it has always had.
///
/// It keeps no state: a caller that must not write a file it found unreadable, older or broken and not set aside
/// remembers that itself (``Found/keepsFile``). The write checks again that the file on disk is not newer, so files
/// that several processes write under a lock stay safe; the lock is the caller's.
package struct VersionedFile<Content: Codable & Sendable>: Sendable {
    /// Where the file states its version.
    package enum Stamp: Sendable, Hashable {
        /// A top-level `version` key of the file's object, written before `Content`'s own keys and read past by them;
        /// a file without it is broken. `Content` must encode as an object and has no `version` of its own.
        case field
        /// No key for version 1, for dictionary and array roots and strict hand-edited files; a file whose object
        /// has an integer `version` is of that version, and a later version writes the key, as ``field`` does. A
        /// dictionary or array root has no place for it: its kind stays at version 1, and a new layout is a new file.
        case implied
    }

    package typealias Coding = VersionedFileCoding

    /// What a read found.
    package enum Found: Sendable {
        /// No file.
        case missing
        /// The file's content and the version it states, from the oldest version read to ``version``.
        case content(Content, version: Int)
        /// A newer Drakkar's file: reading it could drop what this one does not know, and a write would erase it.
        case newer(version: Int)
        /// A file older than this Drakkar reads: from ``read()``, only the user's file that could not be set aside.
        case older(version: Int)
        /// The file is there but could not be read, in the C library's words.
        case unreadable(reason: String)
        /// The file is not JSON of its version's shape; ``VersionedFile/setAside()`` keeps it for fixing by hand.
        case broken(any Error)

        /// Whether this run must leave the file as it is: newer, older or unreadable.
        ///
        /// A broken file is the caller's to set aside, or to keep when it cannot be.
        package var keepsFile: Bool {
            switch self {
            case .newer, .older, .unreadable: true
            case .missing, .content, .broken: false
            }
        }

        /// The content, `nil` for anything else.
        package var content: Content? {
            if case .content(let content, _) = self { content } else { nil }
        }
    }

    package let url: URL
    /// The version written.
    package let version: Int
    /// The oldest version read.
    package let oldestVersion: Int
    package let kind: DataFileKind
    package let stamp: Stamp
    /// The file's mode; `nil` keeps the mode of the file it replaces, and a new file gets what the umask gives.
    package let mode: mode_t?
    /// Where the temporary file of a write goes instead of beside the file, on the same volume.
    package let temporaryFolder: URL?
    package let coding: Coding
    /// True for a cache any build rebuilds even when newer: a write replaces a newer build's file too.
    package let replacesNewer: Bool
    /// The file this one's content was part of, read while there is none of its own.
    package let splitFrom: DataFileSplit?
    /// True for a file of a folder of one file per element: the files kept beside it have names starting with a dot,
    /// which a listing of the elements skips (``sibling(marked:)``).
    package let inElementFolder: Bool
    private let upgrade: @Sendable (JSONValue, Int) throws -> JSONValue
    private let kindOfVersion: @Sendable (Int) -> DataFileKind
    private let readsOldCopies: Bool

    /// A file of the versions `versions` lists: written as the last, read back to the first.
    package init<Versions: DataFileVersions>(
        url: URL,
        versions: Versions.Type,
        stamp: Stamp = .field,
        mode: mode_t? = 0o600,
        temporaryFolder: URL? = nil,
        coding: Coding = .readable,
        replacesNewer: Bool = false,
        splitFrom: DataFileSplit? = nil,
        inElementFolder: Bool = false
    ) {
        precondition(Versions.countsUpByOne, "\(Versions.self) skips a version")
        precondition(!replacesNewer || Versions.kind == .cache, "Only a cache replaces a newer file")
        self.url = url
        version = Versions.current.rawValue
        oldestVersion = Versions.oldest.rawValue
        kind = Versions.kind
        self.stamp = stamp
        self.mode = mode
        self.temporaryFolder = temporaryFolder
        self.coding = coding
        self.replacesNewer = replacesNewer
        self.splitFrom = splitFrom
        self.inElementFolder = inElementFolder
        upgrade = { try Versions.upgrade($0, from: $1) }
        kindOfVersion = { Versions.kind(ofVersion: $0) }
        readsOldCopies = Versions.readsOldCopies
    }

    /// Reads the file; a broken one stays where it is, an older one is settled (``settlingOlder(_:)``).
    ///
    /// With no file, the file ``splitFrom`` names reads in its place while it is of a version the split reads
    /// (``version(splitFrom:)``): the caller writes its content to a file of its own before that file is written over,
    /// and tells it from the file's own by ``readNotingSplit()``.
    package func read() -> Found {
        readNotingSplit().found
    }

    /// Reads the file as ``read()`` does, telling whether what it found is of the file ``splitFrom`` names, read in
    /// place of a file of its own.
    package func readNotingSplit() -> (found: Found, fromSplit: Bool) {
        read(settlingOlder: true)
    }

    /// Reads the file as ``read()`` does, but leaves one older than ``oldestVersion`` where it is, as
    /// ``Found/older(version:)``: for a reader of a file other processes write, where only a writer, under the
    /// writers' lock, sets it aside, so a reader of another build cannot move a file just written.
    package func readLeavingOlder() -> Found {
        read(settlingOlder: false).found
    }

    private func read(settlingOlder settles: Bool) -> (found: Found, fromSplit: Bool) {
        do {
            if let data = try Self.contents(of: url) {
                return (settles ? settlingOlder(decode(data)) : decode(data), false)
            }
        } catch {
            return (.unreadable(reason: ErrorText.of(error)), false)
        }
        do {
            guard let found = try readSplitFrom() else { return (.missing, false) }
            return (found, true)
        } catch {
            return (.unreadable(reason: ErrorText.of(error)), true)
        }
    }

    /// Reads the file for a change of it: a broken one is first set aside (``setAside()``), and an older one
    /// settled (``settlingOlder(_:)``), so the write that follows overwrites nothing that could still be fixed or read.
    ///
    /// - Returns: The content; `nil` when there is no file, or it was set aside.
    /// - Throws: ``VersionedFileError/newer(version:)``, ``VersionedFileError/older(version:)`` or
    ///   ``VersionedFileError/readFailed(reason:)`` when the file must be left as it is.
    package func contentToChange() throws(VersionedFileError) -> Content? {
        switch read() {
        case .missing:
            return nil
        case .content(let content, _):
            return content
        case .newer(let version):
            throw .newer(version: version)
        case .older(let version):
            throw .older(version: version)
        case .unreadable(let reason):
            throw .readFailed(reason: reason)
        case .broken:
            guard setAside() != nil else { throw .readFailed(reason: "It does not read and could not be set aside.") }
            return nil
        }
    }

    /// Replaces the file with `content` as ``write(_:)`` does, once a broken one is set aside (``contentToChange()``),
    /// so what may still be fixed by hand is not written over.
    ///
    /// - Throws: What ``contentToChange()`` and ``write(_:)`` throw.
    package func replace(with content: Content) throws(VersionedFileError) {
        _ = try contentToChange()
        try write(content)
    }

    /// Changes the content and writes it, from `empty` when there is no file or it was set aside
    /// (``contentToChange()``).
    ///
    /// - Throws: What ``contentToChange()`` and ``write(_:)`` throw.
    package func update(from empty: Content, _ change: (inout Content) throws(VersionedFileError) -> Void)
        throws(VersionedFileError)
    {
        var content = try contentToChange() ?? empty
        try change(&content)
        try write(content)
    }

    /// What the file of `version` holds (``DataFileVersions/kind(ofVersion:)``).
    package func kind(ofVersion version: Int) -> DataFileKind {
        kindOfVersion(version)
    }

    /// The version of this file that the file ``splitFrom`` names, of `version`, reads as; `nil` when it is not read.
    package func version(splitFrom version: Int) -> Int? {
        switch splitFrom?.reading {
        case nil:
            nil
        case .continued(let ownSince):
            version < ownSince && version >= oldestVersion ? version : nil
        case .taken(let taken, let readsAs, _):
            version == taken ? readsAs : nil
        }
    }

    /// What the file ``splitFrom`` names holds of this one; `nil` when there is no such file or it is of a version the
    /// split does not read.
    private func readSplitFrom() throws(POSIXError) -> Found? {
        guard let splitFrom, let data = try Self.contents(of: splitFrom.url), let stated = statedVersion(of: data),
            let own = version(splitFrom: stated)
        else { return nil }
        guard case .taken(_, _, let part) = splitFrom.reading else { return decode(data) }
        do {
            let decoder = decoder()
            let whole = try decoder.decode(JSONValue.self, from: data)
            return .content(try content(of: try part(whole), at: own, decoder: decoder), version: own)
        } catch {
            return .broken(error)
        }
    }

    /// What `found`, decoded from the file's bytes on disk, leaves of a file older than ``oldestVersion``.
    ///
    /// Such a file reads as missing: the user's, as its version's kind tells, is first moved aside (``OlderFiles``)
    /// and stays ``Found/older(version:)`` when it cannot be; a cache is written over by the next write. A caller that
    /// reads the bytes itself passes ``decode(_:)`` through it.
    package func settlingOlder(_ found: Found) -> Found {
        if case .content(_, let version) = found { removeExpiredCopies(before: version) }
        guard case .older(let older) = found else { return found }
        switch kind(ofVersion: older) {
        case .cache:
            return .missing
        case .userData:
            if OlderFiles.setAside(url, version: older, hidden: inElementFolder) != nil { return .missing }
            let movedByAnother = access(url.path(percentEncoded: false), F_OK) != 0
            return movedByAnother ? .missing : found
        }
    }

    private func removeExpiredCopies(before version: Int) {
        guard !readsOldCopies else { return }
        for earlier in stride(from: 1, to: version, by: 1) {
            OlderFiles.removeExpired(sibling(marked: "v\(earlier)"))
        }
    }

    /// What `data`, read from the file by the caller, holds.
    package func decode(_ data: Data) -> Found {
        let decoder = decoder()
        let read: Read
        do {
            read = try decoder.decode(Read.self, from: data)
        } catch {
            return .broken(error)
        }
        guard let found = read.version ?? (stamp == .implied ? 1 : nil) else {
            return .broken(
                DecodingError.keyNotFound(
                    VersionKey.version,
                    DecodingError.Context(codingPath: [], debugDescription: "The file states no version")
                )
            )
        }
        if found > version { return .newer(version: found) }
        if found < oldestVersion { return .older(version: found) }
        guard found < version else {
            switch read.content {
            case .success(let content): return .content(content, version: found)
            case .failure(let error): return .broken(error)
            }
        }
        do {
            return .content(
                try content(of: try decoder.decode(JSONValue.self, from: data), at: found, decoder: decoder),
                version: found
            )
        } catch {
            return .broken(error)
        }
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = coding.dates.decoding
        return decoder
    }

    /// The content of `file`, the JSON of a file of `version`, taken to the current version.
    private func content(of file: JSONValue, at version: Int, decoder: JSONDecoder) throws -> Content {
        let current = version < self.version ? try upgrade(file, version) : file
        return try decoder.decode(Content.self, from: try JSONEncoder().encode(current))
    }

    /// Replaces the file with `content`, stamped ``version``, through ``AtomicFile``, making its folder when needed;
    /// the user's file of an older version is first copied aside (``keepOlderCopy()``).
    ///
    /// - Throws: ``VersionedFileError/newer(version:)`` when the file on disk is newer by now, unless
    ///   ``replacesNewer``.
    package func write(_ content: Content) throws(VersionedFileError) {
        let data = try encode(content)
        try keepOlderCopy()
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try AtomicFile.write(data, to: url, mode: mode, temporaryFolder: temporaryFolder)
        } catch {
            throw .writeFailed(reason: ErrorText.of(error))
        }
    }

    /// Checks the file on disk before a write, and keeps a copy of the user's file of an older version.
    ///
    /// A newer file stops the write, unless ``replacesNewer``; an older one of the user's, as its version's kind
    /// tells, is copied to `<name>.v<version>.<extension>` beside it (``sibling(marked:)``), the copy of an earlier
    /// version removed. A caller that writes the bytes of ``encode(_:)`` itself calls it first.
    ///
    /// - Throws: ``VersionedFileError/newer(version:)``, or ``VersionedFileError/writeFailed(reason:)`` when the copy
    ///   could not be made.
    package func keepOlderCopy() throws(VersionedFileError) {
        if replacesNewer && kind(ofVersion: oldestVersion) == .cache { return }
        guard let data = try? Self.contents(of: url), let found = statedVersion(of: data) else { return }
        if found > version {
            if replacesNewer { return }
            throw .newer(version: found)
        }
        guard found < version, kind(ofVersion: found) == .userData else { return }
        let copy = sibling(marked: "v\(found)")
        do {
            try AtomicFile.write(data, to: copy, mode: mode, temporaryFolder: temporaryFolder)
        } catch {
            throw .writeFailed(reason: ErrorText.of(error))
        }
        for earlier in stride(from: 1, to: found, by: 1) {
            _ = unlink(sibling(marked: "v\(earlier)").path(percentEncoded: false))
        }
    }

    /// The bytes of the file for `content`, stamped ``version``, for a caller that writes them itself.
    package func encode(_ content: Content) throws(VersionedFileError) -> Data {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = []
        if coding.pretty { formatting.insert(.prettyPrinted) }
        if coding.sortedKeys { formatting.insert(.sortedKeys) }
        if !coding.escapesSlashes { formatting.insert(.withoutEscapingSlashes) }
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = coding.dates.encoding
        do {
            return try encoder.encode(Stamped(content: content, version: statesVersion ? version : nil))
        } catch {
            encodeLog.error("A data file's content did not encode", error: error, context: url.lastPathComponent)
            throw .encodeFailed(reason: ErrorText.of(error))
        }
    }

    /// Moves the file to `<name>.broken.<extension>` beside it (``BrokenFile``).
    ///
    /// - Returns: Where it went; `nil` when it could not be moved.
    package func setAside() -> URL? {
        BrokenFile.setAside(url, hidden: inElementFolder)
    }

    /// The file kept beside this one under `mark`: `<name>.<mark>.<extension>`, its name starting with a dot
    /// ``inElementFolder``; `v<N>` is the copy before a write, `v<N>.old` the set-aside older file, `broken` the
    /// set-aside broken one.
    package func sibling(marked mark: String) -> URL {
        OlderFiles.sibling(of: url, marked: mark, hidden: inElementFolder)
    }

    /// Removes the file; one that is not there is no failure.
    package func remove() throws(VersionedFileError) {
        guard unlink(url.path(percentEncoded: false)) == 0 || errno == ENOENT else {
            throw .writeFailed(reason: ErrorText.of(errno: errno))
        }
    }

    /// Whether a write states the version: an implied file states every version after 1.
    private var statesVersion: Bool {
        stamp == .field || version > 1
    }

    /// The version `data` states, `nil` when there is none to tell.
    private func statedVersion(of data: Data) -> Int? {
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { return nil }
        return header.version ?? (stamp == .implied ? 1 : nil)
    }

    private static func contents(of file: URL) throws(POSIXError) -> Data? {
        let descriptor = open(file.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let taken = bytes.withUnsafeMutableBytes { readBytes(descriptor, $0.baseAddress, $0.count) }
            if taken == 0 { return data }
            if taken > 0 {
                data.append(contentsOf: bytes.prefix(taken))
            } else if errno != EINTR {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    /// The version a file's object states: an integer `version`, `nil` for anything else.
    private struct Header: Decodable {
        var version: Int?

        init(from decoder: any Decoder) throws {
            let container = try? decoder.container(keyedBy: VersionKey.self)
            version = (try? container?.decodeIfPresent(Int.self, forKey: .version)) ?? nil
        }
    }

    /// The version and the content of a file, in one parse: the content of a version outside those read is not
    /// used.
    private struct Read: Decodable {
        var version: Int?
        var content: Result<Content, any Error>

        init(from decoder: any Decoder) throws {
            version = try Header(from: decoder).version
            content = Result { try Content(from: decoder) }
        }
    }

    /// The content with the version before its keys; no version writes no key.
    private struct Stamped: Encodable {
        var content: Content
        var version: Int?

        func encode(to encoder: any Encoder) throws {
            if let version {
                var container = encoder.container(keyedBy: VersionKey.self)
                try container.encode(version, forKey: .version)
            }
            try content.encode(to: encoder)
        }
    }

    private enum VersionKey: String, CodingKey {
        case version
    }
}

/// The file that held the content of a ``VersionedFile`` until it was split off into a file of its own, read while
/// there is none (``VersionedFile/version(splitFrom:)``).
package struct DataFileSplit: Sendable {
    package let url: URL
    let reading: Reading

    /// How the file split from reads as the file of its own.
    enum Reading: Sendable {
        /// The file's versions go on from the other's: one of an earlier version than `ownSince`, the first of the
        /// file of its own, that the file reads goes through the file's steps.
        case continued(ownSince: Int)
        /// The file's versions are its own: the other of `version` reads as the file's `readsAs`, of what `part`
        /// takes of its JSON.
        case taken(version: Int, readsAs: Int, part: @Sendable (JSONValue) throws -> JSONValue)
    }

    /// The file at `url`, whose versions the file split off it goes on numbering from `ownSince`, its first version
    /// of a file of its own.
    package init(_ url: URL, ownSince: Int) {
        self.url = url
        reading = .continued(ownSince: ownSince)
    }

    /// The file at `url`, split off at its `version` into a file numbered on its own: of that version it reads as
    /// the file's `readsAs`, of the JSON `part` takes of it, a step as deterministic as the file's own.
    package init(
        _ url: URL,
        version: Int,
        readsAs: Int,
        part: @escaping @Sendable (JSONValue) throws -> JSONValue
    ) {
        self.url = url
        reading = .taken(version: version, readsAs: readsAs, part: part)
    }
}

/// The layout of the bytes of a ``VersionedFile``, as each file has always had them.
package struct VersionedFileCoding: Sendable, Hashable {
    /// How dates are written.
    package enum Dates: Sendable, Hashable {
        /// Seconds since 2001, JSONEncoder's default.
        case secondsSince2001
        case iso8601
        case iso8601Milliseconds
    }

    package var pretty: Bool
    package var sortedKeys: Bool
    package var escapesSlashes: Bool
    package var dates: Dates

    package init(pretty: Bool, sortedKeys: Bool, escapesSlashes: Bool, dates: Dates = .iso8601) {
        self.pretty = pretty
        self.sortedKeys = sortedKeys
        self.escapesSlashes = escapesSlashes
        self.dates = dates
    }

    /// For a file people may open: indented, keys sorted, `/` as it is.
    package static let readable = VersionedFileCoding(pretty: true, sortedKeys: true, escapesSlashes: false)
    /// `JSONEncoder()` as it comes: one line, keys in no set order, `/` escaped.
    package static let compact = VersionedFileCoding(pretty: false, sortedKeys: false, escapesSlashes: true)

    /// The same layout with dates written as `dates`.
    package func dates(_ dates: Dates) -> VersionedFileCoding {
        var coding = self
        coding.dates = dates
        return coding
    }
}

/// Why a ``VersionedFile`` was not written.
package enum VersionedFileError: Error, Sendable, Hashable {
    /// The file on disk is a newer Drakkar's.
    case newer(version: Int)
    /// The file on disk is older than this Drakkar reads and could not be set aside.
    case older(version: Int)
    /// The file on disk could not be read, or is broken and could not be set aside.
    case readFailed(reason: String)
    case encodeFailed(reason: String)
    case writeFailed(reason: String)
}

extension VersionedFileError: UserFacingError {
    package var sentence: String {
        switch self {
        case .newer(let version): "It was written by a newer Drakkar (version \(version))."
        case .older(let version): "It was written by an older Drakkar (version \(version)) and could not be set aside."
        case .readFailed(let reason), .encodeFailed(let reason), .writeFailed(let reason): reason
        }
    }
}

/// The one place a data file that does not read goes, so a save does not erase what may still be fixed by hand.
package enum BrokenFile {
    /// Moves `file` to `<name>.broken.<extension>` beside it, replacing an older one.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - hidden: Whether the name starts with a dot, for a folder of one file per element.
    /// - Returns: Where it went; `nil` when it could not be moved.
    package static func setAside(_ file: URL, hidden: Bool = false) -> URL? {
        let broken = OlderFiles.sibling(of: file, marked: "broken", hidden: hidden)
        guard rename(file.path(percentEncoded: false), broken.path(percentEncoded: false)) == 0 else { return nil }
        return broken
    }
}

/// The C library's `read`, which ``VersionedFile/read()`` hides inside the type.
private let encodeLog = DrakkarLog(.storage)

private func readBytes(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    read(descriptor, buffer, count)
}
