import DrakkarRemote
import DrakkarServices
import Foundation

enum AppBuild {
    /// The version stamped by `Scripts/package_app.sh`; `0.0.0` in `swift run`.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    /// This build of the app, the one its servers' host matches: as `Scripts/package_app.sh` stamped it, or for
    /// `swift run` its version and the date of its executable.
    static var build: String { HostBuildName.app() }
}
