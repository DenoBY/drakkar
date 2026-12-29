package enum TerminalCopyLimits {
    package static let queuedOutput = 1 << 20
}

package enum TerminalCopyScope: Sendable, Hashable {
    /// Both screens while a program is on the alternate one; the reader's scrollback stays.
    case screen
    case scrollback
}

package enum TerminalCopyPiece<Size: Sendable & Hashable>: Sendable, Hashable {
    /// The terminal at this point as VT, taken between escape sequences, which resets the reader's terminal itself
    /// whatever state it is in. The reader takes the size first. It also comes unasked, in place of output a slow
    /// reader has not taken.
    case snapshot(TerminalCopyScope, [UInt8], Size)
    /// Bytes the program wrote, cut anywhere: inside an escape sequence or a character too.
    case output([UInt8])
    /// The terminal has a new size, which its window or its program gave it. One that grew fills up from its scrollback:
    /// a reader without the same one takes a new snapshot.
    case resized(Size)
}

package struct TerminalCopyQueue<Size: Sendable & Hashable>: Sendable {
    package private(set) var pieces: [TerminalCopyPiece<Size>] = []
    package var owed: TerminalCopyScope?
    private var queuedOutput = 0

    package init(owed: TerminalCopyScope? = nil) {
        self.owed = owed
    }

    /// A scrollback the reader was still to get stays owed: a snapshot of the screen would leave it without.
    package mutating func owe(_ scope: TerminalCopyScope) {
        let holdsScrollback = pieces.contains { if case .snapshot(.scrollback, _, _) = $0 { true } else { false } }
        owed = holdsScrollback || owed == .scrollback ? .scrollback : scope
        drop()
    }

    package mutating func drop() {
        pieces = []
        queuedOutput = 0
    }

    package mutating func takeFirst() -> TerminalCopyPiece<Size>? {
        guard !pieces.isEmpty else { return nil }
        let piece = pieces.removeFirst()
        if case .output(let bytes) = piece { queuedOutput -= bytes.count }
        return piece
    }

    package mutating func add(snapshot scope: TerminalCopyScope, _ bytes: [UInt8], _ size: Size) {
        owed = nil
        pieces.removeAll { if case .snapshot = $0 { false } else { true } }
        queuedOutput = 0
        pieces.append(.snapshot(scope, bytes, size))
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
