package enum RelayDialFailure: Error, Sendable, Hashable {
    case unreachable
    case timedOut
    case proxyRefused(status: Int?)
    case notTrusted
    case noRootCertificates
    case notUpgraded(status: Int, retryAfter: Duration?)
    case cancelled

    private static let longestRetryAfter = 60 * 60

    package static func notUpgraded(status: Int, retryAfterHeader: String?) -> Self {
        // Any proxy on the way can name a day, or a number no Duration holds.
        let seconds = retryAfterHeader.flatMap { Int($0) }.map { min(max($0, 0), longestRetryAfter) }
        return .notUpgraded(status: status, retryAfter: seconds.map { .seconds($0) })
    }

    package var end: RelayEnd {
        switch self {
        case .notUpgraded(let status, let retryAfter): .notUpgraded(status: status, retryAfter: retryAfter)
        case .cancelled: .closedHere
        case .unreachable, .timedOut, .proxyRefused, .notTrusted, .noRootCertificates: .lost
        }
    }
}
