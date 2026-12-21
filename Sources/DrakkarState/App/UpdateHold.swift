import Foundation

/// An update the updater downloaded in the background and holds for Restart now, until the update cycle that holds it
/// ends.
///
/// Sparkle runs no other cycle while one holds an installation: any end of a cycle while an update is held, an abort
/// with an error or the cycle's finish, is the held one's, and its installation does nothing after it.
package struct UpdateHold {
    /// The held update, also once Restart now took its installation, until its cycle ends.
    package private(set) var offer: UpdateOffer?
    /// Sparkle's block that installs the held update, also once Restart now took it, until its cycle ends: a restart
    /// the user refused leaves the cycle open.
    package private(set) var installation: (() -> Void)?
    private var isTaken = false

    package init() {}

    /// Holds `offer`, which `installNow` installs at once and relaunches.
    package mutating func hold(_ offer: UpdateOffer, installNow: @escaping () -> Void) {
        self.offer = offer
        installation = installNow
        isTaken = false
    }

    /// The update a check answers as ready; `nil` sends the check to the updater.
    package var ready: UpdateOffer? { isTaken ? nil : offer }

    /// Takes the installation for Restart now; `nil` when none is held, and Restart goes through a check.
    package mutating func takeInstallation() -> (() -> Void)? {
        defer { isTaken = true }
        return isTaken ? nil : installation
    }

    /// Ends the hold, as the update cycle ended.
    ///
    /// - Returns: The update it held, `nil` when none was.
    package mutating func cycleEnded() -> UpdateOffer? {
        defer { self = UpdateHold() }
        return offer
    }
}
