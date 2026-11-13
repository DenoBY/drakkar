/// A first-in, first-out queue with O(1) amortized removal from the front.
struct Fifo<Element> {
    private var storage: [Element] = []
    private var head = 0

    var isEmpty: Bool { head == storage.count }
    var count: Int { storage.count - head }
    var first: Element? { isEmpty ? nil : storage[head] }
    var elements: ArraySlice<Element> { storage[head...] }

    mutating func append(_ element: Element) {
        storage.append(element)
    }

    mutating func removeFirst() -> Element {
        let element = storage[head]
        head += 1
        if head > 32, head * 2 >= storage.count {
            storage.removeFirst(head)
            head = 0
        }
        return element
    }

    /// Removes elements from the back while they match.
    mutating func removeLast(while matches: (Element) -> Bool) {
        while storage.count > head, let last = storage.last, matches(last) {
            storage.removeLast()
        }
    }

    /// Keeps only the elements that match, in order.
    mutating func keep(where matches: (Element) -> Bool) {
        storage = storage[head...].filter(matches)
        head = 0
    }
}

extension Fifo: Sendable where Element: Sendable {}
