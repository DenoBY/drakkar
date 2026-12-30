import DrakkarHost
import DrakkarProtocol

struct SessionCopyChunk: Hashable {
    static let headerBytes = 5
    static let mostContent = DataChunk.maximumBytes - headerBytes - rowsBytes
    private static let rowsBytes = 4
    private static let scrollbackBit: UInt8 = 1 << 0
    private static let lastPartBit: UInt8 = 1 << 1
    private static let tailBit: UInt8 = 1 << 2

    var size: TerminalSize
    var scope = TerminalSnapshotScope.screen
    var isLastPart = false
    var content: [UInt8]

    init(size: TerminalSize, scope: TerminalSnapshotScope = .screen, isLastPart: Bool = false, content: [UInt8]) {
        self.size = size
        self.scope = scope
        self.isLastPart = isLastPart
        self.content = content
    }

    init?(bytes: [UInt8]) {
        guard bytes.count >= Self.headerBytes else { return nil }
        func number(at index: Int) -> UInt16 { UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]) }
        size = TerminalSize(cols: number(at: 1), rows: number(at: 3))
        isLastPart = bytes[0] & Self.lastPartBit != 0
        guard bytes[0] & Self.tailBit != 0 else {
            scope = bytes[0] & Self.scrollbackBit == 0 ? .screen : .scrollback
            content = Array(bytes[Self.headerBytes...])
            return
        }
        guard bytes.count >= Self.headerBytes + Self.rowsBytes else { return nil }
        scope = .tail(rows: Int(number(at: 5)) << 16 | Int(number(at: 7)))
        content = Array(bytes[(Self.headerBytes + Self.rowsBytes)...])
    }

    var bytes: [UInt8] {
        var flags = isLastPart ? Self.lastPartBit : 0
        var numbers = [size.cols, size.rows]
        switch scope {
        case .screen: break
        case .scrollback: flags |= Self.scrollbackBit
        case .tail(let rows):
            flags |= Self.scrollbackBit | Self.tailBit
            let rows = UInt32(clamping: rows)
            numbers += [UInt16(rows >> 16), UInt16(truncatingIfNeeded: rows)]
        }
        return [flags] + numbers.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } + content
    }
}
