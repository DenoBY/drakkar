package enum RelayRefusal: UInt16, Sendable, Hashable, CaseIterable {
    case malformed = 4400
    case denied = 4401
    case unknownRoom = 4404
    case replaced = 4409
    case closed = 4410
    case tooBig = 4413
    case alreadyUsed = 4423
    case updateRequired = 4426
    case rateLimited = 4429
    case busy = 4503
    case slow = 4508
}

package enum RelayEnd: Error, Sendable, Hashable {
    case closedHere
    case refused(RelayRefusal)
    case lost
    case notEntered
    case violation
    case overloaded
    case notUpgraded(status: Int, retryAfter: Duration?)
}
