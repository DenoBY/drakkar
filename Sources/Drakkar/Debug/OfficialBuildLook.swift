#if DEBUG
import DrakkarServices
import DrakkarState
import Foundation

/// A scenario's launch dressed as the official build for the website's pictures, its data and behaviour unchanged.
///
/// The version is a release's and the updater ``HarnessUpdater``, which finds Drakkar up to date and asks nobody; the
/// Settings status bar names the files in `~/Library/Application Support/Drakkar`, not in the scenario's root.
struct OfficialBuildLook {
    /// What Settings › General shows: `Drakkar 0.1.0 · up to date` with Check now.
    private static let updaterState = "settings-general-update-uptodate"
    /// The data folder as the user's launch shows it.
    private static let userFolder = "~/Library/Application Support/Drakkar/"

    let version = HarnessUpdater.version(for: updaterState)
    /// The scenario's data folder as its paths spell it: as given and with its links resolved.
    private let folders: [String]

    init(folder: AppSupportFolder) {
        let url = folder.url.standardizedFileURL
        folders = Set([url, url.resolvingSymlinksInPath()].map(Self.folderPath)).sorted()
    }

    /// A new stand-in updater for one launch.
    func makeUpdater() -> any AppUpdater {
        HarnessUpdater(state: Self.updaterState)
    }

    /// `path` as the status bar shows it: in the user's data folder when it is in the scenario's.
    func shown(_ path: String) -> String {
        guard let folder = folders.first(where: { path.hasPrefix($0) }) else { return path }
        return Self.userFolder + path.dropFirst(folder.count)
    }

    private static func folderPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.hasSuffix("/") ? path : path + "/"
    }
}
#endif
