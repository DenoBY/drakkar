import Foundation

/// The consecutive ports a workspace owns, so servers of two workspaces never fight over one port.
package struct PortBlock: Sendable, Hashable, Codable {
    /// The first port, also `$PORT`.
    package var base: Int
    /// How many ports the block holds.
    package var count: Int

    package init(base: Int, count: Int) {
        self.base = base
        self.count = count
    }

    /// The last port of the block.
    package var last: Int {
        base + count - 1
    }

    /// Every port of the block.
    package var ports: ClosedRange<Int> {
        base...max(base, last)
    }

    /// True when the two blocks share a port.
    package func overlaps(_ other: PortBlock) -> Bool {
        base <= other.last && other.base <= last
    }

    /// The block as the sidebar shows it, such as `41010–41019`.
    package var label: String {
        "\(base)–\(last)"
    }
}

/// Why no block of ports could be given out.
package enum PortAllocationError: Error, Sendable, Hashable {
    /// Every block of the range is taken or has a port in use.
    case exhausted
}

/// Picks the block of ports a new workspace gets: the first aligned block of the range that no
/// workspace holds and whose ports are all free.
///
/// Pure: whether a port is in use is asked of the `isFree` probe the caller passes.
package struct PortBlockAllocator: Sendable, Hashable {
    /// The ports blocks are taken from; far from the usual dev ports and below the ephemeral range.
    package var range: ClosedRange<Int>
    /// Ports per block; blocks start at multiples of it.
    package var blockSize: Int

    /// The range and size every workspace's block comes from.
    package static let standard = PortBlockAllocator(range: 41000...48999, blockSize: 10)

    package init(range: ClosedRange<Int>, blockSize: Int) {
        self.range = range
        self.blockSize = max(1, blockSize)
    }

    /// Returns every aligned block that fits in the range, lowest first.
    package var blocks: [PortBlock] {
        let remainder = range.lowerBound % blockSize
        let first = remainder == 0 ? range.lowerBound : range.lowerBound + blockSize - remainder
        return stride(from: first, through: range.upperBound - blockSize + 1, by: blockSize).map {
            PortBlock(base: $0, count: blockSize)
        }
    }

    /// Returns the first block that overlaps none of `taken` and that `isFree` accepts.
    ///
    /// - Parameters:
    ///   - taken: Blocks workspaces already hold, used or not right now.
    ///   - isFree: Whether every port of a candidate block can be bound now; asked lowest block first,
    ///     only for blocks not taken.
    /// - Returns: The block.
    /// - Throws: `PortAllocationError.exhausted` when no block is left.
    package func allocate(
        taken: [PortBlock],
        isFree: (PortBlock) -> Bool
    ) throws(PortAllocationError) -> PortBlock {
        for block in blocks where !taken.contains(where: block.overlaps) && isFree(block) {
            return block
        }
        throw .exhausted
    }
}
