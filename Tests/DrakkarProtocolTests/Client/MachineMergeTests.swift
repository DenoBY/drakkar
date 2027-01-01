import DrakkarProtocol
import Foundation
import Testing

/// Lists of several machines in one: each machine's order kept, the machines' by time with their clocks' offsets.
@Suite("Lists of several machines")
struct MachineMergeTests {
    struct Item: Equatable {
        var name: String
        var at: Date
    }

    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ name: String, _ seconds: TimeInterval) -> Item {
        Item(name: name, at: now.addingTimeInterval(seconds))
    }

    @Test("Each machine's own order stays; the machines' items go by time, newest first")
    func byTime() {
        let mac = MachineMerge.Source(machine: "", items: [item("m2", -10), item("m1", -30)])
        // The server's own order puts s2 before s1 though their times say otherwise: its order wins.
        let server = MachineMerge.Source(machine: "dev-1", items: [item("s2", -40), item("s1", -20)])
        let merged = MachineMerge.newestFirst([mac, server], time: \.at).map(\.name)
        #expect(merged == ["m2", "m1", "s2", "s1"])
    }

    @Test("A clock off by more than the tolerance is read with its offset; a closer one as this Mac's")
    func skew() {
        let mac = MachineMerge.Source(machine: "", items: [item("m", -10)])
        // Its clock is a minute ahead: what it stamped 30 s ago by this Mac's clock reads 30 s in the future.
        let ahead = MachineMerge.Source(machine: "dev-1", offset: 60, items: [item("s", 30)])
        #expect(MachineMerge.newestFirst([mac, ahead], time: \.at).map(\.name) == ["m", "s"])
        // A second off is the network's: taken as one clock, the later stamp is the newer.
        let close = MachineMerge.Source(machine: "dev-1", offset: 1, items: [item("s", -5)])
        #expect(MachineMerge.newestFirst([mac, close], time: \.at).map(\.name) == ["s", "m"])
    }

    @Test("Items of the same moment go by machine, the same way every time")
    func ties() {
        let first = MachineMerge.Source(machine: "a", items: [item("a", 0)])
        let second = MachineMerge.Source(machine: "b", items: [item("b", 0)])
        #expect(MachineMerge.newestFirst([second, first], time: \.at).map(\.name) == ["a", "b"])
    }
}
