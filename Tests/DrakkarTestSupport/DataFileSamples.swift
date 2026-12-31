import DrakkarLocalFiles
import DrakkarModel
import Foundation
import Testing

/// One kind of data file and its samples, each the file a released Drakkar wrote: `<fixtures>/v<X.Y.Z>/<sample>`.
///
/// ``check(in:)`` expects of each sample what the kind's versions make of it today: the current version reads and is
/// written back as the same bytes; a version the steps take to the current one is copied aside on the first write and
/// not again; one older than the oldest version read is set aside, or rebuilt for a cache. A file that states a newer
/// version, or one just older than the oldest, made from the newest sample, is neither read nor written over, or
/// handled as older. Deleting the oldest version flips what its samples expect, with no change to the test.
package struct DataFileSamples: Sendable, CustomTestStringConvertible {
    /// The name of the samples, the file's own unless two kinds share it.
    package let sample: String
    /// The name of the kind, when its samples are another kind's: a file split off it.
    private let name: String?
    private var old: Set<Exemption> = []
    private let verify: @Sendable (_ samples: [Data], _ old: Set<Exemption>) async throws -> Void

    package var testDescription: String { name ?? sample }

    /// What a sample's file written back by today's Drakkar keeps of its bytes.
    package enum Bytes: Sendable {
        /// All of them.
        case same
        /// The same JSON in as many bytes, object keys in another order: a file written without sorted keys.
        case anyKeyOrder
        /// Every key and value of the sample, among keys today's content encodes and the sample's had not.
        case keysAdded
        /// Every key and value of the sample but the keys of these names, which today's content no longer encodes.
        case keysDropped(Set<String>)
    }

    package enum Exemption: Sendable {
        case snakeOrIdKeys
        case secondsSince2001
        case systemMode
    }

    /// The samples `sample` of the kind whose file `file` makes in a fresh folder.
    ///
    /// - Parameters:
    ///   - sample: The name of the samples in each release's folder.
    ///   - name: The kind's name, for samples of the file it was split off (``VersionedFile/splitFrom``): only those of
    ///     a version the split reads, or older than the oldest read, are the kind's.
    ///   - bytes: What the current version's sample keeps of its bytes when written back.
    ///   - file: The kind's file in the folder given.
    ///   - write: How the kind's writer writes the file, for one that writes the bytes itself; `nil` for
    ///     ``VersionedFile/write(_:)``.
    /// - Returns: The kind's row of a table of samples.
    package static func of<Content: Codable & Sendable>(
        _ sample: String,
        as name: String? = nil,
        bytes: Bytes = .same,
        file: @escaping @Sendable (URL) async throws -> VersionedFile<Content>,
        write: (@Sendable (Content, VersionedFile<Content>) throws -> Void)? = nil
    ) -> DataFileSamples {
        DataFileSamples(sample: sample, name: name) { samples, old in
            try await Check(
                bytes: bytes,
                ofSplitFrom: name != nil,
                make: file,
                writer: write ?? { try $1.write($0) },
                old: old
            )
            .run(samples)
        }
    }

    package func excusing(_ parts: Exemption...) -> DataFileSamples {
        var samples = self
        samples.old = Set(parts)
        return samples
    }

    /// Checks every release's sample in `fixtures`, the folder of the releases' folders.
    package func check(in fixtures: URL) async throws {
        let releases = try FileManager.default.contentsOfDirectory(atPath: fixtures.path(percentEncoded: false))
            .filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
        let samples = try releases.compactMap { release -> Data? in
            let file = fixtures.appending(path: "\(release)/\(sample)", directoryHint: .notDirectory)
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
            return try Data(contentsOf: file)
        }
        try #require(!samples.isEmpty, "No sample \(sample) in \(fixtures.path(percentEncoded: false))")
        try await verify(samples, old)
    }
}

private struct Check<Content: Codable & Sendable> {
    let bytes: DataFileSamples.Bytes
    let ofSplitFrom: Bool
    let make: @Sendable (URL) async throws -> VersionedFile<Content>
    let writer: @Sendable (Content, VersionedFile<Content>) throws -> Void
    let old: Set<DataFileSamples.Exemption>

    func run(_ given: [Data]) async throws {
        let decoding = try TempFolder()
        let reader = try await make(decoding.url)
        let samples = try given.filter { try !ofSplitFrom || Self.isOwn($0, of: reader) }
        let newest = samples.last { reader.decode($0).content != nil }
        let content = newest.flatMap { reader.decode($0).content }
        var written: [Data] = []
        var modes: Set<Int?> = []
        for sample in samples {
            let folder = try TempFolder()
            let file = try await make(folder.url)
            let statedVersion = try Self.statedVersion(of: sample, stamp: file.stamp)
            let stated = try #require(statedVersion, "The sample states no version")
            if let split = file.splitFrom, let own = file.version(splitFrom: stated) {
                try splitOff(sample, of: stated, readsAs: own, file: file, from: split.url)
                written.append(try Data(contentsOf: file.url))
                modes.insert(try Self.mode(of: file.url))
                continue
            }
            try #require(stated <= file.version, "A sample of version \(stated), newer than \(file.version)")
            if stated < file.oldestVersion {
                try await setAside(sample, of: stated, content: content, in: folder.url)
            } else if stated < file.version {
                try upgraded(sample, of: stated, file: file)
                written.append(try Data(contentsOf: file.url))
                modes.insert(try Self.mode(of: file.url))
            } else {
                try current(sample, file: file)
                written.append(try Data(contentsOf: file.url))
                modes.insert(try Self.mode(of: file.url))
            }
        }
        try standard(written)
        #expect(modes.isEmpty || (modes == [0o600]) != old.contains(.systemMode), "Modes: \(modes)")
        guard let newest, let content else { return }
        try await newer(newest, content: content)
        try await older(newest, content: content)
    }

    private func standard(_ written: [Data]) throws {
        let found = OldLayout(in: try written.map(Self.json))
        #expect(
            found.keys.isEmpty != old.contains(.snakeOrIdKeys),
            "Keys not in camelCase with ID: \(found.keys.sorted())"
        )
        #expect(found.dates.isEmpty != old.contains(.secondsSince2001), "Seconds since 2001: \(found.dates.sorted())")
    }

    /// The current version reads, and its content is written back as the same bytes.
    private func current(_ sample: Data, file: VersionedFile<Content>) throws {
        try Self.put(sample, at: file.url)
        guard case .content(let content, let version) = file.read() else {
            Issue.record("The sample of the current version did not read: \(file.read())")
            throw SampleError.notRead
        }
        #expect(version == file.version)
        try writer(content, file)
        let written = try Data(contentsOf: file.url)
        guard case .content(let back, file.version) = file.read() else {
            Issue.record("The file written back did not read as the current version")
            throw SampleError.notRead
        }
        #expect(try Self.json(file.encode(back)) == Self.json(file.encode(content)))
        switch bytes {
        case .same:
            #expect(Self.text(written) == Self.text(sample))
        case .anyKeyOrder:
            #expect(try Self.json(written) == Self.json(sample))
            #expect(written.count == sample.count, "\(Self.text(written)) is not \(Self.text(sample))")
        case .keysAdded:
            #expect(try Self.holds(Self.json(written), Self.json(sample)), "A key of the sample changed or went")
        case .keysDropped(let keys):
            #expect(try Self.json(written) == Self.without(keys, in: Self.json(sample)))
        }
        #expect(try Self.names(beside: file.url) == [file.url.lastPathComponent])
    }

    /// A version the steps take to the current one reads; the first write keeps the sample beside the file, and the
    /// file then reads as the current version, with no copy again.
    private func upgraded(_ sample: Data, of stated: Int, file: VersionedFile<Content>) throws {
        try Self.put(sample, at: file.url)
        guard case .content(let content, let version) = file.read() else {
            Issue.record("The sample of version \(stated) did not read: \(file.read())")
            throw SampleError.notRead
        }
        #expect(version == stated)
        try writer(content, file)
        let copy = file.sibling(marked: "v\(stated)")
        let keepsCopy = file.kind(ofVersion: stated) == .userData
        if keepsCopy { #expect(try Data(contentsOf: copy) == sample) }
        guard case .content(_, file.version) = file.read() else {
            Issue.record("The file written after the upgrade did not read as the current version")
            throw SampleError.notRead
        }
        let names = try Self.names(beside: file.url)
        try writer(content, file)
        #expect(try Self.names(beside: file.url) == names)
        if keepsCopy { #expect(try Data(contentsOf: copy) == sample) }
    }

    /// A sample of the file this kind was split off reads as the kind's version `own` while it has no file of its
    /// own; the write makes its own file, and leaves the other as it was.
    private func splitOff(
        _ sample: Data,
        of stated: Int,
        readsAs own: Int,
        file: VersionedFile<Content>,
        from source: URL
    ) throws {
        try Self.put(sample, at: source)
        guard case (.content(let content, let version), true) = file.readNotingSplit() else {
            Issue.record("The sample of version \(stated) did not read in place of its own file: \(file.read())")
            throw SampleError.notRead
        }
        #expect(version == own)
        try writer(content, file)
        guard case .content(_, file.version) = file.read() else {
            Issue.record("The file written from the sample did not read as the current version")
            throw SampleError.notRead
        }
        #expect(try Data(contentsOf: source) == sample)
        #expect(
            try Self.names(beside: file.url).sorted()
                == [file.url.lastPathComponent, source.lastPathComponent].sorted()
        )
    }

    /// A version older than the oldest read: the user's file is moved aside and reads as missing; a cache reads as
    /// missing and the next write makes the current version.
    private func setAside(_ sample: Data, of stated: Int, content: Content?, in folder: URL) async throws {
        let file = try await make(folder)
        try Self.put(sample, at: file.url)
        guard case .missing = file.read() else {
            Issue.record("A file of version \(stated), older than \(file.oldestVersion), did not read as missing")
            return
        }
        switch file.kind(ofVersion: stated) {
        case .userData:
            #expect(try Data(contentsOf: file.sibling(marked: "v\(stated).old")) == sample)
            #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))
        case .cache:
            guard let content else { return }
            try writer(content, file)
            guard case .content(_, file.version) = file.read() else {
                Issue.record("The cache was not written anew as the current version")
                return
            }
        }
    }

    /// The sample stating a version past the current one is neither read nor written over, unless the kind replaces
    /// a newer file; a root that cannot state a version is skipped.
    private func newer(_ sample: Data, content: Content) async throws {
        let folder = try TempFolder()
        let file = try await make(folder.url)
        let raised = file.version + 1
        guard let newer = try Self.restated(sample, version: raised) else { return }
        try Self.put(newer, at: file.url)
        guard case .newer(raised) = file.read() else {
            Issue.record("A file of version \(raised) did not read as newer: \(file.read())")
            return
        }
        if file.replacesNewer {
            try writer(content, file)
            guard case .content(_, file.version) = file.read() else {
                Issue.record("The newer cache was not replaced")
                return
            }
        } else {
            #expect(throws: VersionedFileError.newer(version: raised)) { try writer(content, file) }
            #expect(try Data(contentsOf: file.url) == newer)
            #expect(try Self.names(beside: file.url) == [file.url.lastPathComponent])
        }
    }

    /// The sample stating the version before the oldest read, for a file whose root can state it.
    private func older(_ sample: Data, content: Content) async throws {
        let folder = try TempFolder()
        let file = try await make(folder.url)
        let stated = file.oldestVersion - 1
        guard file.stamp == .field || stated >= 1, let older = try Self.restated(sample, version: stated) else {
            return
        }
        try await setAside(older, of: stated, content: content, in: folder.url)
    }

    /// Whether `sample`, of the file `file` was split off, is one of `file` too.
    private static func isOwn(_ sample: Data, of file: VersionedFile<Content>) throws -> Bool {
        guard let stated = try statedVersion(of: sample, stamp: file.stamp) else { return true }
        return file.version(splitFrom: stated) != nil || stated < file.oldestVersion
    }

    private static func mode(of file: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions] as? Int
    }

    private static func put(_ data: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private static func statedVersion(of data: Data, stamp: VersionedFile<Content>.Stamp) throws -> Int? {
        try json(data)["version"]?.intValue ?? (stamp == .implied ? 1 : nil)
    }

    /// `data` with `version` as its version; `nil` for a root that is not an object.
    private static func restated(_ data: Data, version: Int) throws -> Data? {
        guard case .object(var object) = try json(data) else { return nil }
        object["version"] = .number(Double(version))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(JSONValue.object(object))
    }

    private static func json(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func text(_ data: Data) -> String {
        String(bytes: data, encoding: .utf8) ?? "\(data.count) bytes that are not UTF-8"
    }

    /// True when `whole` has every key of the objects of `part` with the same value, arrays element by element.
    private static func holds(_ whole: JSONValue, _ part: JSONValue) -> Bool {
        switch (whole, part) {
        case (.object(let whole), .object(let part)):
            part.allSatisfy { key, value in whole[key].map { holds($0, value) } ?? false }
        case (.array(let whole), .array(let part)):
            whole.count == part.count && zip(whole, part).allSatisfy { holds($0, $1) }
        default:
            whole == part
        }
    }

    /// `value` without the object keys named `keys`, at any depth.
    private static func without(_ keys: Set<String>, in value: JSONValue) -> JSONValue {
        switch value {
        case .object(let object):
            .object(object.filter { !keys.contains($0.key) }.mapValues { without(keys, in: $0) })
        case .array(let array):
            .array(array.map { without(keys, in: $0) })
        default:
            value
        }
    }

    private static func names(beside file: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: file.deletingLastPathComponent().path(percentEncoded: false)
        )
        .sorted()
    }

    private enum SampleError: Error {
        case notRead
    }
}

package struct OldLayout: Sendable, Equatable {
    package private(set) var keys: Set<String> = []
    package private(set) var dates: Set<Double> = []

    private static let secondsFrom2016To2039 = 5e8..<1.2e9

    package init(in files: [JSONValue]) {
        for file in files { collect(file) }
    }

    private mutating func collect(_ value: JSONValue) {
        switch value {
        case .object(let object):
            for (key, value) in object {
                if Self.isOld(key) { keys.insert(key) }
                collect(value)
            }
        case .array(let array):
            for value in array { collect(value) }
        case .number(let number):
            if Self.secondsFrom2016To2039.contains(number) { dates.insert(number) }
        case .null, .bool, .string:
            break
        }
    }

    private static func isOld(_ key: String) -> Bool {
        guard key.first?.isLowercase == true, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
            return false
        }
        return key.contains("_") || key.hasSuffix("Id")
    }
}
