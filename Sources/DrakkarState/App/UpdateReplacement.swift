import Foundation

/// The replacement of a downloaded update by a newer one.
///
/// While the installer of a downloaded update runs, Sparkle resumes it rather than read the appcast. So the
/// installation is cancelled first, over one or more of Sparkle's cycles, and a check after it downloads the newer one.
package struct UpdateReplacement {
    /// How an update cycle of Sparkle's ended.
    package enum End: Sendable, Hashable {
        /// Without an error, or with no installer left to resume.
        case quietly
        /// With nothing newer, or with an update another try would find no better, such as a damaged one.
        case settled
        /// The appcast or the update was not sent.
        case notSent
    }

    /// What to do after a cycle's end.
    package enum Step: Sendable, Hashable {
        case nothing
        /// Check in the background: it cancels the installation, or downloads the newer update once it is cancelled.
        case check(after: Duration)
        /// Check again in about an hour.
        case tryLater
    }

    private enum Stage {
        case none
        case cancelling(checks: Int)
        case downloading
    }

    private var stage = Stage.none

    package init() {}

    package var isUnderWay: Bool {
        if case .none = stage { false } else { true }
    }

    /// True until the installation is known to be cancelled: Sparkle must let it go rather than install it.
    package var isCancelling: Bool {
        if case .cancelling = stage { true } else { false }
    }

    package mutating func begin() {
        stage = .cancelling(checks: 0)
    }

    /// The newer update started downloading, or a check the user asked for offers it.
    package mutating func foundNewer() {
        if isCancelling { stage = .downloading }
    }

    /// Ends it: the newer update is ready, or the user answered it or turned automatic updates off.
    package mutating func end() {
        stage = .none
    }

    package mutating func cycleEnded(_ end: End) -> Step {
        switch (stage, end) {
        case (.none, _), (.downloading, .quietly): return .nothing
        case (_, .settled):
            stage = .none
            return .nothing
        case (_, .notSent):
            stage = .downloading
            return .tryLater
        case (.cancelling(let checks), .quietly):
            guard checks < Self.checkLimit else {
                stage = .cancelling(checks: 0)
                return .tryLater
            }
            stage = .cancelling(checks: checks + 1)
            // One cycle lets the installation go and one cancels it; more wait for an installer slow to quit.
            return .check(after: checks < 2 ? .zero : .seconds(1))
        }
    }

    private static let checkLimit = 10
}
