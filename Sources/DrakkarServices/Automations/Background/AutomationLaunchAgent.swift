import DrakkarModel
import Foundation
import ServiceManagement

/// How launchd sees the background program's job.
package enum LaunchJobStatus: Sendable, Hashable {
    case notLoaded
    case loaded
    /// Taken out of launchd, with a copy still finishing: it can't be put back until that copy leaves.
    case leaving
}

/// The commands of `launchctl` the background program's job needs; tests never reach the real launchd.
package protocol LaunchControl: Sendable {
    /// Loads the job of the file `plist`, returning the status `launchctl` exits with.
    func bootstrap(plist: URL) async -> Int32

    /// Takes the job out; it returns at once and the running copy gets SIGTERM.
    func bootout(label: String) async -> Int32

    /// Starts the job now, returning the status: 0 also when a copy already runs and none starts.
    func kickstart(label: String) async -> Int32

    /// Says how launchd sees the job.
    func status(label: String) async -> LaunchJobStatus

    /// Returns whether the user turned the job off in Login Items.
    ///
    /// `bootstrap` does not say: it loads a job turned off there, against the user's choice.
    func isTurnedOff(plist: URL) async -> Bool
}

extension LaunchControl {
    package func isTurnedOff(plist: URL) async -> Bool { false }
}

/// ``LaunchControl`` on `/bin/launchctl` in the user's GUI domain.
package struct SystemLaunchControl: LaunchControl {
    package func isTurnedOff(plist: URL) async -> Bool {
        SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval
    }

    private static let timeout = Duration.seconds(10)

    private let processes: any ProcessRunner
    private let domain: String

    /// Creates the control.
    ///
    /// - Parameter processes: Runs `launchctl`.
    package init(processes: any ProcessRunner) {
        self.processes = processes
        domain = "gui/\(getuid())"
    }

    package func bootstrap(plist: URL) async -> Int32 {
        await launchctl(["bootstrap", domain, plist.path(percentEncoded: false)]).status
    }

    package func bootout(label: String) async -> Int32 {
        await launchctl(["bootout", "\(domain)/\(label)"]).status
    }

    package func kickstart(label: String) async -> Int32 {
        await launchctl(["kickstart", "\(domain)/\(label)"]).status
    }

    package func status(label: String) async -> LaunchJobStatus {
        let result = await launchctl(["print", "\(domain)/\(label)"])
        return Self.status(printStatus: result.status, printed: result.stdoutText)
    }

    /// Reads what `launchctl print` says of a job; only a job that was told to leave shows `SIGTERMed`.
    static func status(printStatus: Int32, printed: String) -> LaunchJobStatus {
        guard printStatus == 0 else { return .notLoaded }
        return printed.contains("SIGTERMed") ? .leaving : .loaded
    }

    private func launchctl(_ arguments: [String]) async -> ProcessResult {
        let request = ProcessRequest(executable: "/bin/launchctl", arguments: arguments, timeout: Self.timeout)
        return (try? await processes.run(request)) ?? ProcessResult(status: -1)
    }
}

/// What decides whether the job should exist.
package struct AutomationLaunchState: Sendable, Hashable {
    package var mode: AutomationRunMode
    /// Whether any automation has its tick.
    package var hasTicks: Bool
    /// Whether this process runs from a `.app`: a job must not point at a build folder.
    package var isFromApp: Bool
    /// Whether the data folder is the user's own: a job would run that folder's automations forever.
    package var usesStandardFolder: Bool

    package init(mode: AutomationRunMode, hasTicks: Bool, isFromApp: Bool, usesStandardFolder: Bool) {
        self.mode = mode
        self.hasTicks = hasTicks
        self.isFromApp = isFromApp
        self.usesStandardFolder = usesStandardFolder
    }
}

/// What ``AutomationLaunchAgent/sync(_:)`` found or did.
package enum AutomationLaunchOutcome: Sendable, Hashable {
    /// The job is in launchd.
    case installed
    /// The job is out of launchd.
    case removed
    /// This launch is not the user's real one, so it neither installed nor removed anything.
    case leftAlone
    /// A copy on its way out holds the job's place: try again at the next tick.
    case retryLater
    /// launchd refused the job with no copy in the way: it is turned off in Login Items. `Run now` starts the
    /// subcommand by itself.
    case turnedOff
    case failed(reason: String)
}

/// The background program's job: `~/Library/LaunchAgents/<bundle id>.automations.plist`.
package struct AutomationLaunchAgent: Sendable {
    /// launchd lets a copy finish for this long after SIGTERM; longer than a run's limit, or `bootout` kills runs.
    package static let exitTimeOut = 3700
    /// Seconds between starts, which launchd skips while a copy lives.
    package static let startInterval = 60

    /// The job's label.
    package let label: String
    /// The job's file.
    private let bundleID: String
    package let plist: URL
    private let program: String
    private let control: any LaunchControl

    /// Creates the agent's description; nothing is touched until asked.
    ///
    /// - Parameters:
    ///   - bundleID: The app's bundle id.
    ///   - launchAgents: The folder of launchd's files, `~/Library/LaunchAgents`.
    ///   - program: The absolute path of Drakkar's binary.
    ///   - control: Talks to launchd.
    package init(bundleID: String, launchAgents: URL, program: String, control: any LaunchControl) {
        self.bundleID = bundleID
        label = "\(bundleID).automations"
        plist = launchAgents.appending(path: "\(label).plist", directoryHint: .notDirectory)
        self.program = program
        self.control = control
    }

    /// The file's content: no environment or proxy goes in, the program reads those when it has something to run.
    package func plistData() throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: [
                "Label": label,
                // Without it Login Items lists the job under the developer's name, with no icon.
                "AssociatedBundleIdentifiers": [bundleID],
                "ProgramArguments": [program] + AutomationCommand.scheduleRun.arguments,
                "StartInterval": Self.startInterval,
                "ExitTimeOut": Self.exitTimeOut,
            ] as [String: Any],
            format: .xml,
            options: 0
        )
    }

    /// Brings launchd to what `state` asks; call it when a tick or the mode changes, at launch, and on a retry.
    ///
    /// At launch this is what checks the job's path: a moved app rewrites the file and loads the job again.
    ///
    /// - Parameter state: What decides.
    /// - Returns: What happened.
    @discardableResult
    package func sync(_ state: AutomationLaunchState) async -> AutomationLaunchOutcome {
        guard state.isFromApp, state.usesStandardFolder else { return .leftAlone }
        return state.mode == .always && state.hasTicks ? await install() : await remove()
    }

    private func install() async -> AutomationLaunchOutcome {
        let wanted: Data
        do {
            wanted = try plistData()
        } catch {
            return .failed(reason: "The job's file could not be made: \(error.localizedDescription)")
        }
        let isCurrent = (try? Data(contentsOf: plist)) == wanted
        if !isCurrent {
            do throws(PersistenceError) {
                try JSONFile.write(wanted, to: plist, permissions: 0o644)
            } catch {
                return .failed(reason: "\(plist.path(percentEncoded: false)) can't be written: \(error)")
            }
        }
        if await control.isTurnedOff(plist: plist) { return .turnedOff }
        switch await control.status(label: label) {
        case .leaving:
            return .retryLater
        case .loaded:
            if isCurrent { return .installed }
            _ = await control.bootout(label: label)
        case .notLoaded:
            break
        }
        guard await control.bootstrap(plist: plist) != 0 else { return .installed }
        // Status 5 says both: a leaving copy shows in `print`, a job turned off with `launchctl disable` does not.
        return await control.status(label: label) == .notLoaded ? .turnedOff : .retryLater
    }

    private func remove() async -> AutomationLaunchOutcome {
        if await control.status(label: label) == .loaded {
            _ = await control.bootout(label: label)
        }
        // Removed only after `bootout`: launchd reads the file no more, and a missing one is fine.
        try? FileManager.default.removeItem(at: plist)
        return .removed
    }

    /// Starts the job now.
    ///
    /// - Returns: Whether launchd took it; a job that is not there refuses.
    func kickstart() async -> Bool {
        await control.kickstart(label: label) == 0
    }
}

/// What the app asks of the background program, through files only.
package struct AutomationBackgroundControl: Sendable {
    private let folder: AppSupportFolder
    private let requests: AutomationRequestFolder
    private let modes: AutomationModeStore
    private let agent: AutomationLaunchAgent
    private let ownsJob: Bool
    private let processes: any ProcessRunner
    /// The absolute path of Drakkar's own binary.
    package let program: String
    private let now: @Sendable () -> Date

    /// Creates the control.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - agent: The launchd job.
    ///   - ownsJob: Whether this is the user's real launch; another shares the bundle id, and must never start the
    ///     user's job.
    ///   - processes: Starts the subcommand.
    ///   - program: The absolute path of Drakkar's binary.
    ///   - now: The current moment.
    package init(
        folder: AppSupportFolder,
        agent: AutomationLaunchAgent,
        ownsJob: Bool,
        processes: any ProcessRunner,
        program: String,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        requests = AutomationRequestFolder(folder: folder)
        modes = AutomationModeStore(folder: folder)
        self.agent = agent
        self.ownsJob = ownsJob
        self.processes = processes
        self.program = program
        self.now = now
    }

    /// `Run now`: a request, then launchd; with no job, or when it refuses, the subcommand started by hand.
    ///
    /// - Parameter automation: The automation.
    /// - Throws: `PersistenceError.writeFailed` when the request could not be written.
    package func runNow(_ automation: UUID) async throws(PersistenceError) {
        try requests.submit(.runNow(automationID: automation), now: now())
        await wakeProgram()
    }

    /// `Stop` of one run.
    ///
    /// A copy lives whenever a run does, and it watches the folder.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func stop(_ run: UUID) throws(PersistenceError) {
        try requests.submit(.stop(runID: run), now: now())
    }

    /// `Stop all`.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func stopAll() throws(PersistenceError) {
        try requests.submit(.stopAll, now: now())
    }

    /// Answers a question in the Inbox; its session goes on in the background program.
    ///
    /// - Parameters:
    ///   - item: The question's item.
    ///   - label: The label picked.
    /// - Throws: `PersistenceError.writeFailed`.
    package func answer(_ item: UUID, label: String) async throws(PersistenceError) {
        try requests.submit(.answer(itemID: item, label: label), now: now())
        await wakeProgram()
    }

    private func wakeProgram() async {
        if ownsJob, await agent.kickstart() { return }
        await startProgram()
    }

    /// Changes the mode: the file first, because SIGTERM makes a copy read it. `Off` stops what runs, then the job.
    ///
    /// - Parameters:
    ///   - mode: The mode the user chose.
    ///   - state: The rest of what decides, with `mode` in it.
    /// - Returns: What happened to the job.
    /// - Throws: `PersistenceError.writeFailed`.
    @discardableResult
    package func setMode(
        _ mode: AutomationRunMode,
        state: AutomationLaunchState
    ) async throws(PersistenceError) -> AutomationLaunchOutcome {
        try modes.write(mode)
        if mode == .off { try stopAll() }
        var state = state
        state.mode = mode
        return await agent.sync(state)
    }

    /// Starts the subcommand with nothing tying it to the app: runs under way finish after the app quits.
    package func startProgram() async {
        // `sh` leaves it running and exits. The program comes as `$0`, never as part of the script's text.
        let script = #""$0" "$@" </dev/null >/dev/null 2>&1 &"#
        let request = ProcessRequest(
            executable: "/bin/sh",
            arguments: ["-c", script, program] + AutomationCommand.scheduleRun.arguments
        )
        _ = try? await processes.run(request)
    }
}
