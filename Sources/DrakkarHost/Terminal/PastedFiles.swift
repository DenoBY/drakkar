import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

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

/// Follows no link inside its folder, nor the folder itself: a path may come from a text anyone wrote, and what is
/// removed must be Drakkar's.
package struct PastedFiles: Sendable {
    private enum Shelf: String, CaseIterable {
        /// Only these are read without asking: a file of a chat never gets here.
        case first = "first_files"
        case chat = "chat_files"
    }

    private struct Kept {
        var place: [String]
        var files: [String]
        var bytes: Int
        var lastUse: Int
    }

    package static let lifetime: TimeInterval = 30 * 24 * 3600
    static let mostBytes = 2 << 30
    static let mostFiles = 2000

    private let folder: URL

    package init(folder: URL) {
        self.folder = folder
    }

    /// The path has no space: it pastes as one word.
    package static func ofMac(home: URL) -> PastedFiles {
        PastedFiles(folder: home.appending(path: ".drakkar/files", directoryHint: .isDirectory))
    }

    package func keep(_ bytes: [UInt8], named name: String) throws -> String {
        try keep(bytes, named: name, on: .chat).file.path(percentEncoded: false)
    }

    // MARK: - For agents that do not run yet

    package var first: FirstFiles { FirstFiles(inPastes: folder) }

    package func keepFirst(_ bytes: [UInt8], named name: String) throws -> UUID {
        try keep(bytes, named: name, on: .first).id
    }

    /// The path has no links: Claude allows a file only when a rule names it and what it links to.
    package func pathOfFirst(_ id: UUID) -> String? {
        let place = [Shelf.first.rawValue, id.uuidString]
        guard let name = kept(at: place)?.files.first, case .file(let file) = find(place + [name]) else { return nil }
        Self.markUsed(file)
        return PathKey.realIfPresent(url(place + [name]))
    }

    // MARK: - Reading back

    package func read(_ path: String) throws(HostError) -> [UInt8] {
        guard let place = place(of: path), case .file(let file) = find(place) else { throw .notFound }
        guard file.size <= TerminalPaste.limit else { throw .refused(.tooLarge) }
        Self.markUsed(file)
        let data: Data?
        do {
            data = try file.rest(atMost: TerminalPaste.limit)
        } catch {
            DrakkarLog(.terminal).error("A file given to an agent cannot be read", error: error)
            throw .internal
        }
        guard let data else { throw .refused(.tooLarge) }
        return Array(data)
    }

    private func place(of path: String) -> [String]? {
        let own = PathKey.plain(folder)
        let real = PathKey.realIfPresent(folder.deletingLastPathComponent()).map { "\($0)/\(folder.lastPathComponent)" }
        for root in [own, real].compactMap(\.self) where path.utf8.starts(with: "\(root)/".utf8) {
            let place = path.utf8.dropFirst(root.utf8.count + 1)
                .split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
                .map { String(Substring($0)) }
            if place.count == 3, Shelf(rawValue: place[0]) != nil, UUID(uuidString: place[1]) != nil { return place }
        }
        return nil
    }

    // MARK: - Removing

    package func removeUnused(for age: TimeInterval = Self.lifetime) {
        let oldest = Int(Date().timeIntervalSince1970 - age)
        for kept in allKept where kept.lastUse < oldest {
            guard let own = holder(kept.place), let shelf = holder(Array(kept.place.dropLast())) else { continue }
            withExtendedLifetime((own, shelf)) {
                for name in kept.files { unlinkat(own.descriptor, name, 0) }
                // One that holds something else stays: it is not Drakkar's.
                unlinkat(shelf.descriptor, kept.place[1], AT_REMOVEDIR)
            }
        }
    }

    // MARK: - The folder

    private func keep(_ bytes: [UInt8], named name: String, on shelf: Shelf) throws -> (id: UUID, file: URL) {
        removeUnused()
        let kept = allKept.filter { !$0.files.isEmpty }
        guard kept.count < Self.mostFiles, kept.reduce(bytes.count, { $0 + $1.bytes }) <= Self.mostBytes else {
            throw HostError.refused(.noRoom)
        }
        try FileManager.default.createDirectory(
            at: folder.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let id = UUID()
        let place = [shelf.rawValue, id.uuidString]
        for depth in 0...place.count { try makeFolder(Array(place.prefix(depth))) }
        let file = url(place + [PastedFileName.clean(name)])
        try AtomicFile.write(Data(bytes), to: file, mode: 0o600)
        return (id, file)
    }

    private func makeFolder(_ place: [String]) throws {
        let path = url(place).path(percentEncoded: false)
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw Descriptor.lastError }
        guard let made = holder(place), withExtendedLifetime(made, { fchmod(made.descriptor, 0o700) }) == 0 else {
            throw Descriptor.lastError
        }
    }

    private var allKept: [Kept] {
        Shelf.allCases.flatMap { shelf in
            names(in: [shelf.rawValue]).filter { UUID(uuidString: $0) != nil }
                .compactMap { kept(at: [shelf.rawValue, $0]) }
        }
    }

    private func kept(at place: [String]) -> Kept? {
        guard let own = holder(place) else { return nil }
        defer { withExtendedLifetime(own) {} }
        var status = stat()
        guard fstat(own.descriptor, &status) == 0 else { return nil }
        var kept = Kept(place: place, files: [], bytes: 0, lastUse: status.lastChange)
        for name in names(in: place) {
            guard fstatat(own.descriptor, name, &status, AT_SYMLINK_NOFOLLOW) == 0, status.st_mode & S_IFMT == S_IFREG
            else { continue }
            kept.lastUse = kept.files.isEmpty ? status.lastUse : max(kept.lastUse, status.lastUse)
            kept.files.append(name)
            kept.bytes += Int(status.st_size)
        }
        return kept
    }

    private func names(in place: [String]) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: url(place).path(percentEncoded: false))) ?? []
    }

    private func holder(_ place: [String]) -> Descriptor? {
        UnfollowedEntry.folder([folder.lastPathComponent] + place, in: folder.deletingLastPathComponent())
    }

    private func find(_ place: [String]) -> UnfollowedEntry {
        let path = ([folder.lastPathComponent] + place).joined(separator: "/")
        return UnfollowedEntry.find(path, in: folder.deletingLastPathComponent())
    }

    private func url(_ place: [String]) -> URL {
        place.reduce(folder) { $0.appending(path: $1, directoryHint: .notDirectory) }
    }

    /// A Mac notes few of the reads, and a server may note none.
    private static func markUsed(_ file: Descriptor) {
        futimens(file.descriptor, nil)
    }
}

extension stat {
    fileprivate var lastChange: Int {
        #if canImport(Darwin)
            Int(st_mtimespec.tv_sec)
        #else
            Int(st_mtim.tv_sec)
        #endif
    }

    fileprivate var lastUse: Int {
        #if canImport(Darwin)
            max(Int(st_atimespec.tv_sec), lastChange)
        #else
            max(Int(st_atim.tv_sec), lastChange)
        #endif
    }
}
