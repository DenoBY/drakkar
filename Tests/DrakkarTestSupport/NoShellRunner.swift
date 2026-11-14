import DrakkarModel

/// Runs every program but `/bin/sh`, which never starts.
package final class NoShellRunner: ProcessRunner {
    private let inner: any ProcessRunner

    package init(_ inner: any ProcessRunner) {
        self.inner = inner
    }

    package func run(_ request: ProcessRequest) async throws -> ProcessResult {
        guard request.executable != "/bin/sh" else {
            throw ProcessError.launchFailed(executable: request.executable, reason: "not started")
        }
        return try await inner.run(request)
    }

    package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        inner.stream(request)
    }
}
