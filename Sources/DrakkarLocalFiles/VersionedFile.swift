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

/// A JSON data file of the app or a host, of one explicit version: a newer Drakkar's file is neither read nor written
/// over, an unreadable one is told apart from a broken one, and each file keeps the bytes it has always had.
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
        /// No key written: the file is version 1, for dictionary and array roots and strict hand-edited files. A
        /// file whose object has an integer `version` is of that version, so a later layout can say it is newer.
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
        /// A file older than this Drakkar reads.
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
    package let stamp: Stamp
    /// The file's mode; `nil` keeps the mode of the file it replaces, and a new file gets what the umask gives.
    package let mode: mode_t?
    /// Where the temporary file of a write goes instead of beside the file, on the same volume.
    package let temporaryFolder: URL?
    package let coding: Coding
    /// True for a cache, which any build rebuilds: a write replaces a newer build's file too.
    package let replacesNewer: Bool

    /// A file of `version`, reading back to `oldestVersion`, by default `version` alone.
    ///
    /// An ``Stamp/implied`` version is 1.
    package init(
        url: URL,
        version: Int,
        oldestVersion: Int? = nil,
        stamp: Stamp = .field,
        mode: mode_t? = nil,
        temporaryFolder: URL? = nil,
        coding: Coding = .readable,
        replacesNewer: Bool = false
    ) {
        precondition(stamp == .field || version == 1, "An implied version is 1")
        precondition((oldestVersion ?? version) <= version, "The oldest version read is past the one written")
        self.url = url
        self.version = version
        self.oldestVersion = oldestVersion ?? version
        self.stamp = stamp
        self.mode = mode
        self.temporaryFolder = temporaryFolder
        self.coding = coding
        self.replacesNewer = replacesNewer
    }

    /// Reads the file; a broken one stays where it is.
    package func read() -> Found {
        do {
            guard let data = try Self.contents(of: url) else { return .missing }
            return decode(data)
        } catch {
            return .unreadable(reason: ErrorText.of(error))
        }
    }

    /// What `data`, read from the file by the caller, holds.
    package func decode(_ data: Data) -> Found {
        let decoder = JSONDecoder()
        if coding.dates == .iso8601 { decoder.dateDecodingStrategy = .iso8601 }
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
        switch read.content {
        case .success(let content): return .content(content, version: found)
        case .failure(let error): return .broken(error)
        }
    }

    /// Replaces the file with `content`, stamped `version`, through ``AtomicFile``, making its folder when needed.
    ///
    /// - Parameters:
    ///   - content: The new content.
    ///   - version: The version stated, by default ``version``; an older one only for a file kept in its older
    ///     layout until it moves forward.
    /// - Throws: ``VersionedFileError/newer(version:)`` when the file on disk is newer by now, unless
    ///   ``replacesNewer``.
    package func write(_ content: Content, version: Int? = nil) throws(VersionedFileError) {
        if !replacesNewer, let found = onDiskVersion(), found > self.version { throw .newer(version: found) }
        let data = try encode(content, version: version)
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

    /// The bytes of the file for `content`, stamped `version` (by default ``version``), for a caller that writes
    /// them itself.
    package func encode(_ content: Content, version: Int? = nil) throws(VersionedFileError) -> Data {
        let stated = version ?? self.version
        precondition((oldestVersion...self.version).contains(stated), "A version this file does not read")
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = []
        if coding.pretty { formatting.insert(.prettyPrinted) }
        if coding.sortedKeys { formatting.insert(.sortedKeys) }
        if !coding.escapesSlashes { formatting.insert(.withoutEscapingSlashes) }
        encoder.outputFormatting = formatting
        if coding.dates == .iso8601 { encoder.dateEncodingStrategy = .iso8601 }
        do {
            return try encoder.encode(Stamped(content: content, version: stamp == .field ? stated : nil))
        } catch {
            throw .encodeFailed(reason: String(describing: error))
        }
    }

    /// Moves the file to `<name>.broken.<extension>` beside it (``BrokenFile``).
    ///
    /// - Returns: Where it went; `nil` when it could not be moved.
    package func setAside() -> URL? {
        BrokenFile.setAside(url)
    }

    /// Removes the file; one that is not there is no failure.
    package func remove() throws(VersionedFileError) {
        guard unlink(url.path(percentEncoded: false)) == 0 || errno == ENOENT else {
            throw .writeFailed(reason: ErrorText.of(errno: errno))
        }
    }

    /// The version the file on disk states, `nil` when there is none to tell.
    private func onDiskVersion() -> Int? {
        guard let data = try? Self.contents(of: url),
            let header = try? JSONDecoder().decode(Header.self, from: data)
        else { return nil }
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

/// The layout of the bytes of a ``VersionedFile``, as each file has always had them.
package struct VersionedFileCoding: Sendable, Hashable {
    /// How dates are written.
    package enum Dates: Sendable, Hashable {
        /// Seconds since 2001, JSONEncoder's default.
        case standard
        case iso8601
    }

    package var pretty: Bool
    package var sortedKeys: Bool
    package var escapesSlashes: Bool
    package var dates: Dates

    package init(pretty: Bool, sortedKeys: Bool, escapesSlashes: Bool, dates: Dates = .standard) {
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
    case encodeFailed(reason: String)
    case writeFailed(reason: String)
}

extension VersionedFileError: UserFacingError {
    package var sentence: String {
        switch self {
        case .newer(let version): "It was written by a newer Drakkar (version \(version))."
        case .encodeFailed(let reason), .writeFailed(let reason): reason
        }
    }
}

/// The one place a data file that does not read goes, so a save does not erase what may still be fixed by hand.
package enum BrokenFile {
    /// Moves `file` to `<name>.broken.<extension>` beside it, replacing an older one.
    ///
    /// - Returns: Where it went; `nil` when it could not be moved.
    package static func setAside(_ file: URL) -> URL? {
        let name = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension
        let broken = file.deletingLastPathComponent().appending(
            path: ext.isEmpty ? "\(name).broken" : "\(name).broken.\(ext)",
            directoryHint: .notDirectory
        )
        guard rename(file.path(percentEncoded: false), broken.path(percentEncoded: false)) == 0 else { return nil }
        return broken
    }
}

/// The C library's `read`, which ``VersionedFile/read()`` hides inside the type.
private func readBytes(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    read(descriptor, buffer, count)
}
