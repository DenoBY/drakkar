import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AgentFileLinks {
    /// Runs ``shellFunction`` for an agent copy.
    ///
    /// - Parameters:
    ///   - parent: The checkout the copy was made from.
    ///   - copy: The agent copy.
    ///   - roots: The paths to link, normalized (``WorkspaceCopyList/syncedRoots``); passed as arguments,
    ///     never written into the script.
    ///   - runner: Runs `/bin/sh`.
    ///   - log: Where what the script says and its failure go.
    /// - Returns: The roots not linked because git would see the link; `nil` when the script failed or
    ///   timed out, and some roots may have no link.
    @concurrent
    static func link(
        parent: URL,
        copy: URL,
        roots: [String],
        runner: any ProcessRunner,
        log: any HostLog
    ) async -> [String]? {
        // A glob or a step out of the checkout is no path to link.
        let roots = roots.map(WorkspaceCopyList.normalizedPath).filter(WorkspaceCopyList.namesOnePath)
        guard !roots.isEmpty else { return [] }
        let script = shellFunction + "\nlink_agent_files \"$@\"\n"
        do {
            let result = try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: [
                        "-c", script, "sh", parent.path(percentEncoded: false), copy.path(percentEncoded: false),
                    ] + roots,
                    environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                    timeout: .seconds(60)
                )
            )
            if !result.stderrText.isEmpty { log.info("Linking synced files", detail: result.stderrText) }
            // The function never fails: another status is the shell's own failure.
            guard result.succeeded else {
                log.error("Linking synced files failed with status \(result.status)")
                return nil
            }
            return result.stdoutText.split(separator: "\0").map(String.init).filter(roots.contains)
        } catch {
            log.error("Linking synced files failed", detail: String(describing: error))
            return nil
        }
    }
}
