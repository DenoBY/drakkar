import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Runs git for a client that is not at the machine, where what an agent wrote in the repository must not widen what
/// the client reads: neither `core.worktree` leads to another folder nor `core.fsmonitor` starts a program, and an
/// output no device takes stops git.
struct ConfinedGitRunner: ProcessRunner {
    let base: any ProcessRunner
    var mostOutput = 32 << 20

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        var result = ProcessResult(status: -1)
        for try await event in base.stream(confined(request)) {
            switch event {
            case .stdout(let piece):
                guard result.stdout.count + piece.count <= mostOutput else { throw HostError.refused(.tooLarge) }
                result.stdout.append(piece)
            case .stderr(let piece): result.stderr.append(piece.prefix(max(0, mostOutput - result.stderr.count)))
            case .exited(let status): result.status = status
            }
        }
        try Task.checkCancellation()
        return result
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        base.stream(confined(request))
    }

    private func confined(_ request: ProcessRequest) -> ProcessRequest {
        var request = request
        request.arguments = ["-c", "core.fsmonitor=false"] + request.arguments
        request.environment["GIT_WORK_TREE"] = request.currentDirectory?.path(percentEncoded: false)
        return request
    }
}
