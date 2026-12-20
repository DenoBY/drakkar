import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// The version of the last Drakkar that launched on a data folder.
///
/// A Drakkar older than it stops at launch, before it reads or writes the folder's data: a newer one may have written
/// it in a format the older one does not know.
package struct LastDrakkar: Sendable {
    /// Its file in the data folder.
    package static let fileName = "last-drakkar.json"

    private let url: URL
    private static let log = DrakkarLog(.app)

    package init(folder: AppSupportFolder) {
        url = folder.file(Self.fileName)
    }

    /// The file, version 1.
    var file: VersionedFile<Stamp> {
        VersionedFile(url: url, versions: Versions.self)
    }

    /// Returns whether the app or the background program of `version` stops at launch.
    ///
    /// It stops when a Drakkar newer than it launched on the folder; a build from source never stops.
    package func stopsLaunch(of version: String) -> Bool {
        !DrakkarBuild.isLocal(version) && isNewer(than: version)
    }

    /// Returns whether a Drakkar newer than `version` launched on the folder.
    ///
    /// A file this one does not read is a newer one's too. A file that cannot be read, or a broken one, stops nothing.
    package func isNewer(than version: String) -> Bool {
        switch file.read() {
        case .content(let stamp, _): return Self.isNewer(stamp.drakkar, than: version)
        case .newer: return true
        case .missing, .older, .unreadable, .broken: return false
        }
    }

    /// Records `version` as the last one launched, unless a newer one is recorded or it is a build from source.
    package func record(_ version: String) {
        guard !DrakkarBuild.isLocal(version) else { return }
        let file = file
        if let recorded = file.read().content?.drakkar, !Self.isNewer(version, than: recorded) { return }
        do throws(VersionedFileError) {
            try file.replace(with: Stamp(drakkar: version))
        } catch {
            Self.log.error("Launched version not recorded", error: error)
        }
    }

    /// Whether the version `version` is newer than `other`, number by number: `0.1.10` is newer than `0.1.9`.
    package static func isNewer(_ version: String, than other: String) -> Bool {
        other.numericallyPrecedes(version)
    }

    struct Stamp: Codable, Sendable, Equatable {
        /// Such as `0.4.1`.
        var drakkar: String
    }

    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }
}
