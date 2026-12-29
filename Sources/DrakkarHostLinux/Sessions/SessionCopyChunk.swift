import DrakkarHost
import DrakkarProtocol

struct SessionCopyChunk: Hashable {
    static let headerBytes = 5
    static let mostContent = DataChunk.maximumBytes - headerBytes
    private static let scrollbackBit: UInt8 = 1 << 0
    private static let lastPartBit: UInt8 = 1 << 1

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
        scope = bytes[0] & Self.scrollbackBit == 0 ? .screen : .scrollback
        isLastPart = bytes[0] & Self.lastPartBit != 0
        content = Array(bytes[Self.headerBytes...])
    }

    var bytes: [UInt8] {
        let flags = (scope == .scrollback ? Self.scrollbackBit : 0) | (isLastPart ? Self.lastPartBit : 0)
        let numbers = [size.cols, size.rows].flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        return [flags] + numbers + content
    }
}
