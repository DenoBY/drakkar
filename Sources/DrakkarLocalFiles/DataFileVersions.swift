import DrakkarModel

/// What a data file holds, which decides what becomes of one older than this Drakkar reads.
package enum DataFileKind: Sendable, Hashable {
    /// What the user made or chose: an older file is set aside, not written over, and logged (``OlderFiles``); a
    /// write over a file of an older version keeps a copy of it first.
    case userData
    /// What Drakkar builds again on its own: an older file reads as missing and is written over, silently.
    case cache
}

/// The versions of one kind of data file this Drakkar reads, oldest first, a case each, the raw value its number; the
/// last is the version written.
///
/// The first case is the lower bound: a file older than it is not read (``DataFileKind``). The bound moves only in a
/// commit of its own, which deletes the oldest case and its step; the samples of the released versions stay.
package protocol DataFileVersions: RawRepresentable<Int>, CaseIterable, Sendable where AllCases == [Self] {
    /// What the file of the current version holds.
    static var kind: DataFileKind { get }

    /// What the file of `version` holds, also of one older than the oldest read: a file that held the user's data
    /// until a version split it off stays the user's at those versions.
    static func kind(ofVersion version: Int) -> DataFileKind

    static var readsOldCopies: Bool { get }

    /// The file of this version made the next version's file, `nil` for the last version.
    ///
    /// A step works on the file's JSON, or on types frozen as that version wrote them, never on today's types: those
    /// change, and the step must keep doing what it did.
    func upgraded(_ file: JSONValue) throws -> JSONValue?
}

extension DataFileVersions {
    package static func kind(ofVersion version: Int) -> DataFileKind {
        kind
    }

    package static var readsOldCopies: Bool { false }

    /// The version written.
    static var current: Self {
        guard let last = allCases.last else { preconditionFailure("\(Self.self) has no version") }
        return last
    }

    /// The oldest version read.
    static var oldest: Self {
        guard let first = allCases.first else { preconditionFailure("\(Self.self) has no version") }
        return first
    }

    /// `file`, of the version numbered `version`, taken step by step to ``current``.
    static func upgrade(_ file: JSONValue, from version: Int) throws -> JSONValue {
        guard var index = allCases.firstIndex(where: { $0.rawValue == version }) else {
            throw DataFileUpgradeError.noVersion(version)
        }
        var file = file
        while let next = try allCases[index].upgraded(file) {
            index += 1
            guard index < allCases.count else { throw DataFileUpgradeError.stepPastLast(allCases[index - 1].rawValue) }
            file = next
        }
        guard index == allCases.count - 1 else { throw DataFileUpgradeError.stoppedAt(allCases[index].rawValue) }
        return file
    }

    /// Whether the cases go up one by one: a missing number would be a file no step reads.
    static var countsUpByOne: Bool {
        zip(allCases, allCases.dropFirst()).allSatisfy { $1.rawValue == $0.rawValue + 1 }
    }
}

/// Why a file of an older version did not become the current one: a fault of its versions, not of the file.
package enum DataFileUpgradeError: Error, Sendable, Hashable {
    case noVersion(Int)
    /// The last version gave a step.
    case stepPastLast(Int)
    /// A version before the last gave none.
    case stoppedAt(Int)
}

extension DataFileUpgradeError: UserFacingError {
    package var sentence: String {
        switch self {
        case .noVersion(let version): "This Drakkar does not know version \(version) of the file."
        case .stepPastLast(let version):
            "This Drakkar's upgrade of the file went past version \(version), the last it knows."
        case .stoppedAt(let version): "This Drakkar's upgrade of the file stopped at version \(version)."
        }
    }
}
