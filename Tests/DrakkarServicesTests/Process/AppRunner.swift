import DrakkarTestSupport

@testable import DrakkarServices

extension TempRepository {
    /// The app's runner with the repositories' environment: the Services code under test starts its programs as the
    /// app does, with their process groups and launch failures, not as the tests' own runner.
    static let appRunner = SystemProcessRunner(environment: environment)
}
