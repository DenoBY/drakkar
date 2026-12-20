/// What a version of the Drakkar app says of its build.
package enum DrakkarBuild {
    /// `Scripts/package_app.sh` stamps this when no `VERSION` is given: a local build.
    private static let unstamped = "0.0.0"

    /// True when `version` is that of a build from source, which is never updated.
    package static func isLocal(_ version: String) -> Bool {
        version == unstamped || version.isEmpty
    }
}
