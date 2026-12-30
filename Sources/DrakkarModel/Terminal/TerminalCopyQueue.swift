package enum TerminalCopyLimits {
    package static let queuedOutput = 1 << 20
}

/// From the least to the most: a snapshot of more also answers a request for less.
package enum TerminalCopyScope: Sendable, Hashable, Comparable {
    /// Both screens while a program is on the alternate one; the reader's scrollback stays.
    case screen
    /// The screens under about so many last rows of the scrollback, which has more; all of a shorter one is
    /// ``scrollback``.
    case tail(rows: Int)
    case scrollback
}

package enum TerminalCopyPiece<Size: Sendable & Hashable>: Sendable, Hashable {
    /// The terminal at this point as VT, taken between escape sequences, which resets the reader's terminal itself
    /// whatever state it is in. The reader takes the size first. It stands in its place among the output: a reader
    /// who has all that came before may pass it by.
    case snapshot(TerminalCopyScope, [UInt8], Size)
    /// Bytes the program wrote, cut anywhere: inside an escape sequence or a character too.
    case output([UInt8])
    /// The terminal has a new size, which its window or its program gave it. One that grew fills up from its scrollback:
    /// a reader without the same one takes a new snapshot.
    case resized(Size)
    /// Output a slow reader had not taken was dropped here; a snapshot follows.
    case gap
}

package struct TerminalCopyQueue<Size: Sendable & Hashable>: Sendable {
    package private(set) var pieces: [TerminalCopyPiece<Size>] = []
    package private(set) var owed: TerminalCopyScope?
    package private(set) var awaitsSnapshot: Bool
    private var queuedOutput = 0

    package init(owed: TerminalCopyScope? = nil) {
        self.owed = owed
        awaitsSnapshot = owed != nil
    }

    package mutating func owe(_ scope: TerminalCopyScope) {
        owed = max(owed ?? scope, scope)
    }

    /// A scrollback the reader was still to get is owed again: a snapshot of the screen would leave it without.
    package mutating func fallBehind(owing scope: TerminalCopyScope = .screen) {
        for case .snapshot(let dropped, _, _) in pieces { owe(dropped) }
        owe(scope)
        pieces = [.gap]
        queuedOutput = 0
        awaitsSnapshot = true
    }

    package mutating func takeFirst() -> TerminalCopyPiece<Size>? {
        guard !pieces.isEmpty else { return nil }
        let piece = pieces.removeFirst()
        if case .output(let bytes) = piece { queuedOutput -= bytes.count }
        return piece
    }

    package mutating func takeAll() -> [TerminalCopyPiece<Size>] {
        defer {
            pieces = []
            queuedOutput = 0
        }
        return pieces
    }

    package mutating func add(snapshot scope: TerminalCopyScope, _ bytes: [UInt8], _ size: Size) {
        answered(with: scope)
        pieces.append(.snapshot(scope, bytes, size))
    }

    package mutating func answered(with scope: TerminalCopyScope) {
        if let owed, scope >= owed { self.owed = nil }
        awaitsSnapshot = false
    }

    /// - Returns: False when it goes past ``TerminalCopyLimits/queuedOutput``; it is not queued then.
    package mutating func add(output bytes: UnsafeBufferPointer<UInt8>, joiningUpTo most: Int) -> Bool {
        guard queuedOutput + bytes.count <= TerminalCopyLimits.queuedOutput else { return false }
        queuedOutput += bytes.count
        if case .output(var last) = pieces.last, last.count + bytes.count <= most {
            // Out of the queue first, so that the array grows in place.
            pieces.removeLast()
            last.append(contentsOf: bytes)
            pieces.append(.output(last))
        } else {
            pieces.append(.output(Array(bytes)))
        }
        return true
    }

    package mutating func add(_ size: Size, replacingLastSize replacesLast: Bool = false) {
        if replacesLast, case .resized = pieces.last { pieces.removeLast() }
        pieces.append(.resized(size))
    }
}
