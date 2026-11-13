import DrakkarModel
import Foundation

/// The folder Drakkar keeps its own files in: settings, restore state, Claude Code hook settings.
package struct AppSupportFolder: Sendable, Hashable {
    package var url: URL

    package init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/Drakkar`.
    package static func standard() -> AppSupportFolder {
        AppSupportFolder(url: URL.applicationSupportDirectory.appending(path: "Drakkar", directoryHint: .isDirectory))
    }

    /// The folder `DrakkarEnvironment.supportFolder` names, and the user's own without it.
    package static func current(environment: [String: String]) -> AppSupportFolder {
        guard let custom = environment[DrakkarEnvironment.supportFolder],
            let url = URL(absolutePath: custom, isDirectory: true)
        else { return .standard() }
        return AppSupportFolder(url: url)
    }

    /// Whether this is the user's own folder, not one a test or a harness chose.
    package var isStandard: Bool {
        FilePaths.realPath(of: url) == FilePaths.realPath(of: Self.standard().url)
    }

    /// The URL of a file in the folder.
    package func file(_ name: String) -> URL {
        url.appending(path: name, directoryHint: .notDirectory)
    }
}

/// A Drakkar file that could not be read or written.
package enum PersistenceError: Error, Sendable, Hashable {
    case readFailed(path: String, reason: String)
    case writeFailed(path: String, reason: String)
    /// The file is not JSON of the expected shape.
    case invalidData(path: String, reason: String)
    /// The file is of a version this Drakkar does not read, newer or older; it is left untouched.
    case unsupportedVersion(path: String, version: Int)
}

/// Whole-file reads and atomic writes of small JSON files.
enum JSONFile {
    /// The contents of `url`, `nil` when the file does not exist.
    static func read(_ url: URL) throws(PersistenceError) -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw .readFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// Replaces `url` with `data` in one step, creating the folder when needed.
    ///
    /// The data goes to a temporary file that is then renamed, so a crash mid-write leaves the
    /// old file intact instead of half a JSON document.
    static func write(_ data: Data, to url: URL) throws(PersistenceError) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            throw .writeFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// Replaces `url` with `data` in one step, the file having `permissions` from its creation on.
    ///
    /// The data goes to a temporary file created with `permissions`, which `rename(2)` then puts in
    /// its place: `replaceItemAt` would give it the permissions of the file it replaces.
    ///
    /// - Parameters:
    ///   - data: The new content.
    ///   - url: The file.
    ///   - permissions: Its mode.
    ///   - temporaryFolder: Where the temporary file goes, on the same volume; `nil` for next to `url`.
    /// - Throws: `PersistenceError.writeFailed`.
    static func write(
        _ data: Data,
        to url: URL,
        permissions: mode_t,
        temporaryFolder: URL? = nil
    ) throws(PersistenceError) {
        let folder = url.deletingLastPathComponent()
        let temporaryName = ".\(url.lastPathComponent).\(UUID().uuidString).tmp"
        let temporary = (temporaryFolder ?? folder).appending(path: temporaryName)
        let path = temporary.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, permissions)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(path, url.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw .writeFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// Moves a file that cannot be read to `<name>.broken.<extension>` next to it, replacing an
    /// older one, so a save does not erase what may still be fixed by hand.
    ///
    /// - Returns: Where the file went; `nil` when it could not be moved.
    static func setAside(_ url: URL) -> URL? {
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let broken = url.deletingLastPathComponent().appending(
            path: ext.isEmpty ? "\(name).broken" : "\(name).broken.\(ext)"
        )
        do {
            try? FileManager.default.removeItem(at: broken)
            try FileManager.default.moveItem(at: url, to: broken)
            return broken
        } catch {
            return nil
        }
    }

    /// Encodes `value` for a file people may open: stable key order, readable layout.
    static func encode(_ value: some Encodable, for url: URL) throws(PersistenceError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(value)
        } catch {
            throw .writeFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }
}
