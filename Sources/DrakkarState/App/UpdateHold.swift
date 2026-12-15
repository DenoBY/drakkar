import Foundation

/// An update the updater downloaded in the background and holds for Restart now, until the update cycle that holds it
/// ends.
///
/// Sparkle runs no other cycle while one holds an installation: any end of a cycle while an update is held, an abort
/// with an error or the cycle's finish, is the held one's, and its installation does nothing after it.
package struct UpdateHold {
    /// The held update, also once Restart now took its installation, until its cycle ends.
    package private(set) var offer: UpdateOffer?
    private var installNow: (() -> Void)?

    package init() {}

    /// Holds `offer`, which `installNow` installs at once and relaunches.
    package mutating func hold(_ offer: UpdateOffer, installNow: @escaping () -> Void) {
        self.offer = offer
        self.installNow = installNow
    }

    /// The update a check answers as ready; `nil` sends the check to the updater.
    package var ready: UpdateOffer? { installNow == nil ? nil : offer }

    /// Takes the installation for Restart now; `nil` when none is held, and Restart goes through a check.
    package mutating func takeInstallation() -> (() -> Void)? {
        defer { installNow = nil }
        return installNow
    }

    /// Ends the hold, as the update cycle ended.
    ///
    /// - Returns: The update it held, `nil` when none was.
    package mutating func cycleEnded() -> UpdateOffer? {
        defer { self = UpdateHold() }
        return offer
    }
}
