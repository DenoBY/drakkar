/// What a version of the Drakkar app says of its build.
package enum DrakkarBuild {
    /// `Scripts/package_app.sh` stamps this when no `VERSION` is given: a local build.
    private static let unstamped = "0.0.0"

    /// True when `version` is that of a build from source, which is never updated.
    package static func isLocal(_ version: String) -> Bool {
        version == unstamped || version.isEmpty
    }

    /// Whether the version `version` is newer than `other`, number by number: `0.1.10` is newer than `0.1.9`.
    package static func isNewer(_ version: String, than other: String) -> Bool {
        other.numericallyPrecedes(version)
    }

    package static func version(of build: String) -> String {
        String(build.prefix { $0 != "+" })
    }

    package static func newest(of builds: [String], newerThan build: String) -> String? {
        guard let own = releasedVersion(of: build) else { return nil }
        return builds.filter { releasedVersion(of: $0).map { isNewer($0, than: own) } ?? false }
            .max { isNewer(version(of: $1), than: version(of: $0)) }
    }

    private static func releasedVersion(of build: String) -> String? {
        let version = version(of: build)
        let isNumbered = version.unicodeScalars.first.map { ("0"..."9").contains($0) } ?? false
        return isNumbered && !isLocal(version) ? version : nil
    }
}
