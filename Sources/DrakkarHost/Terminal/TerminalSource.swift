import DrakkarProtocol

/// A running terminal as the engine reaches it, whatever runs it: a window's surface or a session's process.
///
/// What the engine writes and the sizes it asks for take effect in the order it gave them, without a wait; a terminal
/// that is gone drops them.
package protocol TerminalSource: Sendable {
    /// Opens a copy of the terminal, after everything written and held before the call. The engine reads one at a
    /// time: a copy opened before ends.
    ///
    /// - Returns: `nil` when the terminal does not run, such as a tab's that nobody opened yet.
    func openCopy() async -> (any TerminalCopy)?

    /// Sends the program `bytes` as they are: keys a client's terminal has encoded, never a paste.
    func write(_ bytes: [UInt8])

    /// Keeps the terminal at `size`, whatever its window or the clients attached to it ask meanwhile, until `nil`
    /// gives the size back to them.
    func hold(_ size: TerminalSize?)

    func keepForNextRun(_ agent: TerminalAgent?)
}

extension TerminalSource {
    package func keepForNextRun(_ agent: TerminalAgent?) {}
}

/// What a terminal shows, for one reader: a snapshot of its screen first and, from exactly that point on, every byte
/// its program writes.
package protocol TerminalCopy: Sendable {
    /// - Returns: `nil` once the terminal is gone and all it wrote was taken, after ``close()``, or when the task is
    ///   cancelled.
    func next() async -> TerminalPiece?

    /// Asks for a snapshot, which takes the place of what the reader has not taken; one with the scrollback also
    /// answers a request for the screen made before or after it.
    func requestSnapshot(_ scope: TerminalSnapshotScope)

    /// Ends this copy, and none opened after it.
    func close()
}

package enum TerminalSnapshotScope: Sendable, Hashable {
    /// The reader's scrollback stays.
    case screen
    case scrollback
}

package enum TerminalPiece: Sendable, Hashable {
    /// The terminal at this point as VT, taken between escape sequences, which resets the reader's terminal itself. It
    /// also comes unasked, in place of output a slow reader has not taken.
    case snapshot(TerminalSnapshotScope, [UInt8], TerminalSize)
    /// Bytes the program wrote, cut anywhere.
    case output([UInt8])
    case resized(TerminalSize)
}
