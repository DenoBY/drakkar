import Foundation

/// What a launch that found its data folder held does once it tried to hand its folders over.
package enum LaunchHandover: Sendable, Equatable {
    /// The holder runs: it comes forward, then this launch quits.
    case bringForwardAndQuit
    /// This launch quits and brings nothing forward.
    case quit
    /// The holder let the folder go and this launch took it: it starts as the Drakkar of the folder.
    case startHere

    /// The next step of a launch that found its data folder held.
    ///
    /// A holder that still runs comes forward whether or not the request reached its socket: one
    /// that is not listening, while it starts or stops, still shows the user their window. A holder
    /// that is gone or unknown never does: bringing it forward could start a new Drakkar in its place,
    /// with neither this launch's folders nor its data folder.
    ///
    /// - Parameters:
    ///   - holderRunning: The holder's app is known and has not quit.
    ///   - claimedFolder: After a request that did not go through, this launch holds the folder now.
    /// - Returns: What to do.
    package static func next(holderRunning: Bool, claimedFolder: Bool) -> LaunchHandover {
        if claimedFolder { return .startHere }
        return holderRunning ? .bringForwardAndQuit : .quit
    }

    /// The holder's app bundle, which Launch Services opens to bring the holder forward.
    ///
    /// - Parameter holderBundle: Where the holder's app is, as macOS lists it.
    /// - Returns: `nil` for a holder outside an `.app`, such as `swift run`: opened by its path, it
    ///   would start once more instead.
    package static func bundleToOpen(holderBundle: URL?) -> URL? {
        guard let holderBundle, holderBundle.pathExtension == "app" else { return nil }
        return holderBundle
    }
}
