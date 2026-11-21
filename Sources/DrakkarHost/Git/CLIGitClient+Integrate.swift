import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension CLIGitClient {
    package func integrate(_ mode: PullMode, _ target: String, in repository: URL) async throws
        -> IntegrationOutcome
    {
        if let kind = try await stoppedKind(in: repository) {
            throw kind == .merge ? GitError.mergeInProgress : GitError.rebaseInProgress
        }
        guard let commit = try await revision("\(target)^{commit}", in: repository) else {
            throw GitError.commandFailed(command: "rev-parse", status: 1, message: "\(target) is not a commit")
        }
        if try await isAncestor(commit, of: "HEAD", in: repository) { return .upToDate }
        let status = try await status(in: repository)
        // A branch with no commits of its own has nothing to replay: Rebase moves it forward like a merge.
        let fastForward = try await isAncestor("HEAD", of: commit, in: repository)
        let rebases = mode == .rebase && !fastForward
        let stashes =
            rebases
            ? !status.stashablePaths.isEmpty
            : try await updateMeetsUncommitted(status, at: commit, in: repository)
        // By name, so a merge commit names the branch as git's own message does.
        let arguments =
            (mode == .rebase ? ["rebase"] : ["merge", "--no-edit"])
            // The flag either way: the user's `merge.autoStash` or `rebase.autoStash` must not decide it.
            + [stashes ? "--autostash" : "--no-autostash", "--quiet", target]
        let stashBefore = try await stashTop(in: repository)
        let result = try await git(arguments, in: repository, accepting: [0, 1, 2, 128])
        // A stop, not the exit status, tells a merge or rebase that waits from a refusal.
        if let stop = try await operationInProgress(in: repository) { return .stopped(stop) }
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: arguments[0],
                status: result.status,
                message: Self.firstLine(result.stderrText),
                output: result.stderrText
            )
        }
        return .done(uncommitted: try await autostashRestore(after: stashBefore, stashed: stashes, in: repository))
    }
}
