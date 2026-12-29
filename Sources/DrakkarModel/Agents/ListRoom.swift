package struct ListLimits: Hashable, Sendable {
    package private(set) var lines = ToolOutput.maxLines
    package private(set) var characters = ToolOutput.maxCharacters

    package init() {}

    package static let ofOneItem = ListLimits(lines: 20_000, characters: 1_000_000)

    private init(lines: Int, characters: Int) {
        self.lines = lines
        self.characters = characters
    }

    package var halved: ListLimits? {
        guard lines > 1 else { return nil }
        var half = self
        half.lines /= 2
        half.characters /= 2
        return half
    }
}

/// What the texts of one entry of a list share: an entry of any number of them fits an RPC frame.
struct ListRoom {
    var lines: Int
    /// Scalars, not characters: one character may be of any length.
    var scalars: Int
    var leftSomethingOut = false

    init(within limits: ListLimits) {
        lines = limits.lines
        scalars = limits.characters
    }

    mutating func take(_ text: String) -> String {
        let all = text.unicodeScalars
        var end = all.startIndex
        while end < all.endIndex, lines > 0, scalars > 0 {
            scalars -= 1
            if all[end] == "\n" { lines -= 1 }
            end = all.index(after: end)
        }
        lines = max(0, lines - 1)
        if end < all.endIndex { leftSomethingOut = true }
        return String(all[..<end])
    }

    mutating func take<Item>(_ items: [Item], _ cut: (inout Item, inout ListRoom) -> Void) -> [Item] {
        var taken: [Item] = []
        for var item in items {
            guard lines > 0, scalars > 0 else {
                leftSomethingOut = true
                break
            }
            cut(&item, &self)
            taken.append(item)
        }
        return taken
    }
}
