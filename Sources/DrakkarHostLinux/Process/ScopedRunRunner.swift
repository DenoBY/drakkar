import DrakkarHost
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Runs each program of an automation's run, its agent and its scripts, in a transient systemd scope of its own.
///
/// As with sessions (`SessionLauncher`), the daemon's unit stopping, its memory limit or an OOM kill of it do not reach
/// them. Without a user systemd to talk to they start as the daemon's other programs do, and the log says why.
///
/// `systemd-run --scope` becomes the program, so its pid, stdio and exit are the program's own.
package struct ScopedRunRunner: ProcessRunner {
    private let base: any ProcessRunner
    private let systemd: SystemdLookup

    /// Wraps `base`, the daemon's runner; whether the user's systemd answers is asked at the first program.
    ///
    /// - Parameters:
    ///   - base: Runs the programs.
    ///   - log: Where the way runs start, and why, is told.
    package init(base: any ProcessRunner, log: any HostLog) {
        self.base = base
        systemd = SystemdLookup(log: log)
    }

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let scoped = Self.scoped(request, systemdRun: await systemd.systemdRun())
                do {
                    for try await event in base.stream(scoped) { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The request that starts its program in a scope of its own, `request` itself without systemd.
    static func scoped(_ request: ProcessRequest, systemdRun: String?) -> ProcessRequest {
        guard let systemdRun else { return request }
        var scoped = request
        scoped.executable = systemdRun
        scoped.arguments =
            [
                "--user", "--scope", "--collect", "--quiet",
                "--unit=drakkar-automation-\(UUID().uuidString.lowercased())", "--", request.executable,
            ] + request.arguments
        return scoped
    }
}

/// Whether the user's systemd answers, asked once.
private actor SystemdLookup {
    private let log: any HostLog
    private var answer: String??

    init(log: any HostLog) {
        self.log = log
    }

    func systemdRun() async -> String? {
        if let answer { return answer }
        let found: String?
        switch await SessionLauncher.userSystemd() {
        case .available(let systemdRun):
            found = systemdRun
        case .unavailable(let reason):
            log.info("Automations' runs start without scopes of their own: \(reason).")
            found = nil
        }
        answer = .some(found)
        return found
    }
}
