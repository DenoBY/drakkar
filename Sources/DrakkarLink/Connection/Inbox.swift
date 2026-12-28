import Synchronization

package enum InboxLimit {
    /// The relay keeps 5 MiB for a slow receiver, and what the network holds comes with them.
    package static let socket = 8 << 20
    /// An honest peer has up to 4 MiB of DATA unconfirmed, and RPC beside it.
    package static let channel = 8 << 20
    package static let news = 1 << 20
    package static let ofEveryElement = 256
}

package struct Inbox<Element: Sendable>: Sendable {
    package let elements: AsyncStream<Element>
    private let shelf: Shelf<Element>

    package init(mostBytes: Int, last: Element? = nil) {
        let shelf = Shelf(mostBytes: mostBytes, last: last)
        self.shelf = shelf
        elements = AsyncStream(unfolding: { await shelf.next() }, onCancel: { shelf.end(droppingUnread: true) })
    }

    package func put(_ element: Element, byteCount: Int) -> Bool {
        shelf.put(element, byteCount: byteCount)
    }

    package func finish() {
        shelf.end(droppingUnread: false)
    }
}

extension Inbox where Element == RelaySocketEvent {
    package static func ofSocket() -> Self {
        Self(mostBytes: InboxLimit.socket, last: .overflowed)
    }

    package func put(_ message: RelaySocketMessage) -> Bool {
        put(.message(message), byteCount: message.byteCount)
    }
}

private final class Shelf<Element: Sendable>: Sendable {
    private struct Item: Sendable {
        let element: Element
        let byteCount: Int
    }

    private struct State: Sendable {
        var items: [Item?] = []
        var taken = 0
        var byteCount = 0
        var isOver = false
        var reader: CheckedContinuation<Element?, Never>?

        mutating func take() -> Element? {
            guard taken < items.count, let item = items[taken] else { return nil }
            items[taken] = nil
            taken += 1
            byteCount -= item.byteCount
            if taken * 2 >= items.count {
                items.removeFirst(taken)
                taken = 0
            }
            return item.element
        }

        mutating func drop() {
            items = []
            taken = 0
            byteCount = 0
        }
    }

    private enum Look: Sendable {
        case found(Element)
        case over
        case empty
    }

    private let mostBytes: Int
    private let last: Element?
    private let state = Mutex(State())

    init(mostBytes: Int, last: Element?) {
        self.mostBytes = mostBytes
        self.last = last
    }

    func next() async -> Element? {
        await withCheckedContinuation { reader in
            let look = state.withLock { state -> Look in
                if let element = state.take() { return .found(element) }
                if state.isOver { return .over }
                state.reader = reader
                return .empty
            }
            switch look {
            case .found(let element): reader.resume(returning: element)
            case .over: reader.resume(returning: nil)
            case .empty: break
            }
        }
    }

    func put(_ element: Element, byteCount: Int) -> Bool {
        let size = byteCount + InboxLimit.ofEveryElement
        let (reader, fits) = state.withLock { state -> (CheckedContinuation<Element?, Never>?, Bool) in
            guard !state.isOver else { return (nil, true) }
            if let reader = state.reader {
                state.reader = nil
                return (reader, true)
            }
            guard state.byteCount + size <= mostBytes else {
                state.drop()
                if let last { state.items = [Item(element: last, byteCount: 0)] }
                state.isOver = true
                return (nil, false)
            }
            state.items.append(Item(element: element, byteCount: size))
            state.byteCount += size
            return (nil, true)
        }
        reader?.resume(returning: element)
        return fits
    }

    func end(droppingUnread: Bool) {
        let reader = state.withLock { state -> CheckedContinuation<Element?, Never>? in
            state.isOver = true
            if droppingUnread { state.drop() }
            defer { state.reader = nil }
            return state.reader
        }
        reader?.resume(returning: nil)
    }
}
