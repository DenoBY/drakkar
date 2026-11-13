import DrakkarCore
import DrakkarModel
import Foundation
import os

private let programLog = Logger(subsystem: "dev.drakkar", category: "automations")

/// The background program as launchd or the app starts it, `schedule:run`: one copy per data folder, which runs the
/// host's scheduler of automations until nothing runs.
package enum AutomationBackgroundProgram {
    /// Runs one copy to its end, or leaves at once when another copy lives.
    ///
    /// launchd sends SIGTERM for a `bootout`, and a process that does not take it dies with its group.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder, whose lock the copy holds.
    ///   - serve: Serves the scheduler until nothing is left to do; its exit status.
    ///   - terminate: Tells the scheduler of SIGTERM.
    /// - Returns: The exit status.
    package static func run(
        folder: AppSupportFolder,
        serve: @escaping @Sendable () async -> Int32,
        terminate: @escaping @Sendable () async -> Void
    ) async -> Int32 {
        let lock: AutomationBackgroundLock?
        do throws(InstanceError) {
            lock = try AutomationBackgroundLock.claim(folder)
        } catch {
            programLog.error("The background lock failed: \(String(describing: error), privacy: .private)")
            return 1
        }
        guard let lock else { return 0 }
        // A handler rather than SIG_IGN: an ignored signal stays ignored in the programs started later, and Stop
        // would have to wait for SIGKILL.
        signal(SIGTERM) { _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler {
            Task { await terminate() }
        }
        source.resume()
        let status = await serve()
        source.cancel()
        signal(SIGTERM, SIG_DFL)
        return withExtendedLifetime(lock) { status }
    }

    /// Reads the user's environment the way the app does, into a value: nothing is set on this process, whose
    /// children are already running.
    ///
    /// - Parameters:
    ///   - runner: Runs the shell.
    ///   - environment: This process's environment.
    /// - Returns: What the scheduler calls before it runs anything.
    package static func shellEnvironment(
        runner: any ProcessRunner,
        environment: [String: String]
    ) -> @Sendable () async -> [String: String]? {
        {
            let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
            guard let variables = await ShellEnvironment.resolve(runner: runner, shell: shell) else { return nil }
            return ShellEnvironment.merged(app: SessionEnvironment.cleaned(environment), shell: variables)
        }
    }

    /// Posts the scheduler's banners as the user's switches for banners say, with their sounds.
    ///
    /// - Parameters:
    ///   - banners: Posts them, nothing in a process outside a `.app`.
    ///   - settings: The settings on disk, read afresh.
    /// - Returns: What the scheduler calls for each banner.
    package static func banners(
        _ banners: any AutomationBanners,
        settings: @escaping @Sendable () async -> Settings
    ) -> @Sendable (AutomationBanner) async -> Void {
        { banner in
            let category: NoticeCategory =
                switch banner.category {
                case .finished: .finished
                case .needsYou: .needsYou
                }
            let choice = await settings().notifications[category]
            guard choice.macOS else { return }
            let notification = BannerNotification(
                category: category,
                title: banner.title,
                body: banner.body,
                sound: choice.sound,
                notice: banner.notice
            )
            await banners.post(notification)
        }
    }
}
