/// Keeps a machine, or its screen too, from sleeping on its own.
package protocol SleepHold: Sendable {
    /// Holds the machine awake until ``release()``; holding again only names the new reason.
    ///
    /// - Parameter reason: Why, as the machine's list of what keeps it awake shows it.
    /// - Returns: False when the machine refused the hold: it may sleep.
    func hold(reason: String) -> Bool

    /// Lets the machine sleep again; releasing when not held does nothing.
    func release()
}
