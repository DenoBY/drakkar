import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarRemote
import DrakkarServices
import DrakkarTerminal
import Foundation

/// Drakkar's log on this Mac: where it goes, the line each launch starts with, and the mark that tells the next launch
/// this run did not end cleanly.
///
/// libghostty catches a crash itself and exits, so macOS keeps no crash report of it: the mark is what is left.
enum AppLog {
    /// The key of the app's Info.plist that holds GhosttyKit's commit, as `Scripts/package_app.sh` stamps it.
    static let ghosttyKitKey = "DrakkarGhosttyKit"

    /// `~/Library/Logs/Drakkar` for the user's data folder; `Logs` inside one a test or a harness chose, so their
    /// lines and marks stay apart from the user's.
    static func folder(for support: AppSupportFolder) -> URL {
        guard support.isStandard else { return support.url.appending(path: "Logs", directoryHint: .isDirectory) }
        return URL.libraryDirectory.appending(path: "Logs/Drakkar", directoryHint: .isDirectory)
    }

    /// Sends every ``DrakkarLog`` of this process to the system log and the log file: the first thing a process of
    /// this binary does.
    ///
    /// A harness or a scenario learns its data folder later: until ``install(folder:process:)`` its lines go to the
    /// system log alone, never to the user's file.
    ///
    /// - Parameter arguments: The command line, which tells the app from the background program and an MCP server.
    static func install(arguments: [String]) {
        let environment = ProcessInfo.processInfo.environment
        #if DEBUG
            if environment["DRAKKAR_HARNESS"] != nil {
                LogBackends.install(DarwinLogBackend(file: nil))
                return
            }
        #endif
        install(folder: AppSupportFolder.current(environment: environment), process: processName(arguments))
    }

    /// Sends every ``DrakkarLog`` of this process to the system log and the log file of the data folder `support`.
    static func install(folder support: AppSupportFolder, process: String = "app") {
        let file = LogFileQueue(folder: folder(for: support), process: process)
        LogBackends.install(DarwinLogBackend(file: file))
        if let failure = file.failure { DrakkarLog(.app).error("The log file cannot be written", error: failure) }
    }

    /// What a process of this binary is, as each line of the file names it.
    static func processName(_ arguments: [String]) -> String {
        switch AutomationCommand.parse(arguments) {
        case .app, .invalid: "app"
        case .command(.scheduleRun): "schedule"
        case .command: "mcp"
        }
    }

    /// Writes what this launch is: the app's version and build, macOS, GhosttyKit's commit and libghostty's version.
    static func launched(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let ghosttyKit = info[ghosttyKitKey] as? String ?? "unknown"
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        DrakkarLog(.app).notice(
            """
            Drakkar \(version) launched: build \(HostBuildName.app(bundle)), macOS \(system), \
            GhosttyKit \(ghosttyKit), libghostty \(TerminalApp.engineVersion)
            """
        )
    }

    /// The mark of a run of the data folder `support` that has not ended.
    static func runMarker(for support: AppSupportFolder) -> RunMarker {
        RunMarker(file: folder(for: support).appending(path: "running"))
    }

    /// Marks that this run holds its data folder now, and writes when the run before started if it did not end
    /// cleanly.
    ///
    /// - Returns: The mark, to end at a clean quit.
    static func beginRun(of support: AppSupportFolder) -> RunMarker {
        let marker = runMarker(for: support)
        if let started = marker.begin() {
            let time = started.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false))
            DrakkarLog(.app).notice("The previous run did not end cleanly: it started at \(time)")
        }
        return marker
    }
}
