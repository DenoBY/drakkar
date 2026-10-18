/// What a launch that found its data folder held does once it tried to hand its folders over.
package enum LaunchHandover: Sendable, Equatable {
    /// The holder took the folders: it comes forward, then this launch quits.
    case bringForwardAndQuit
    /// This launch quits and brings nothing forward.
    case quit
    /// The holder let the folder go and this launch took it: it starts as the Drakkar of the folder.
    case startHere

    /// The next step of a launch that found its data folder held.
    ///
    /// Only a holder that answered and still runs comes forward. Launch Services starts an app that
    /// is not running anew, and a new Drakkar started that way has neither this launch's folders nor
    /// its data folder.
    ///
    /// - Parameters:
    ///   - delivered: The holder took the request with the folders.
    ///   - holderRunning: The holder's app is known and has not quit.
    ///   - claimedFolder: After a request that did not go through, this launch holds the folder now.
    /// - Returns: What to do.
    package static func next(delivered: Bool, holderRunning: Bool, claimedFolder: Bool) -> LaunchHandover {
        if delivered { return holderRunning ? .bringForwardAndQuit : .quit }
        return claimedFolder ? .startHere : .quit
    }
}
