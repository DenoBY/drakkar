import DrakkarModel
import Foundation
import Testing

struct PortBlockAllocatorTests {
    private let allocator = PortBlockAllocator(range: 41000...41049, blockSize: 10)

    @Test("With nothing taken and every port free, the first block of the range is given")
    func firstFree() throws {
        #expect(try allocator.allocate(taken: []) { _ in true } == PortBlock(base: 41000, count: 10))
    }

    @Test("Blocks other workspaces hold are skipped, even when their ports are free right now")
    func skipsTaken() throws {
        let taken = [PortBlock(base: 41000, count: 10), PortBlock(base: 41020, count: 10)]
        var asked: [Int] = []
        let block = try allocator.allocate(taken: taken) { block in
            asked.append(block.base)
            return true
        }
        #expect(block.base == 41010)
        #expect(asked == [41010])
    }

    @Test("A taken block that is not aligned still rules out every block it overlaps")
    func skipsOverlap() throws {
        let block = try allocator.allocate(taken: [PortBlock(base: 41005, count: 10)]) { _ in true }
        #expect(block.base == 41020)
    }

    @Test("A block with a port in use is skipped")
    func skipsBusy() throws {
        let block = try allocator.allocate(taken: []) { $0.base < 41030 ? false : true }
        #expect(block.base == 41030)
    }

    @Test("Blocks start at multiples of the block size, inside the range")
    func alignment() {
        let odd = PortBlockAllocator(range: 41003...41035, blockSize: 10)
        #expect(odd.blocks.map(\.base) == [41010, 41020])
        #expect(PortBlockAllocator.standard.blocks.first == PortBlock(base: 41000, count: 10))
        #expect(PortBlockAllocator.standard.blocks.last == PortBlock(base: 48990, count: 10))
        #expect(PortBlockAllocator.standard.blocks.allSatisfy { $0.base % 10 == 0 })
    }

    @Test("When every block is taken or busy, allocation fails as exhausted")
    func exhausted() {
        let taken = [PortBlock(base: 41000, count: 20)]
        #expect(throws: PortAllocationError.exhausted) {
            try allocator.allocate(taken: taken) { $0.base == 41010 }
        }
    }

    @Test("Several blocks in a row start at an aligned port and skip a run that overlaps a taken block")
    func severalInARow() throws {
        let block = try allocator.allocate(3, taken: [PortBlock(base: 41010, count: 10)]) { _ in true }
        #expect(block == PortBlock(base: 41020, count: 30))
        #expect(block.part(2, size: 10) == PortBlock(base: 41040, count: 10))
        #expect(throws: PortAllocationError.exhausted) {
            try allocator.allocate(4, taken: [PortBlock(base: 41010, count: 10)]) { _ in true }
        }
    }

    @Test("A block shows as its first and last port")
    func label() {
        #expect(PortBlock(base: 41010, count: 10).label == "41010–41019")
        #expect(PortBlock(base: 41010, count: 10).ports == 41010...41019)
    }

    @Test("A workspace's ports become PORT, DRAKKAR_PORT_BASE and DRAKKAR_PORT_COUNT; none without a block")
    func environment() {
        let variables = WorkspaceEnvironment.variables(ports: PortBlock(base: 41020, count: 10))
        #expect(variables == ["PORT": "41020", "DRAKKAR_PORT_BASE": "41020", "DRAKKAR_PORT_COUNT": "10"])
        #expect(WorkspaceEnvironment.variables(ports: nil).isEmpty)
    }

    @Test("A workspace of several repositories names its projects one per line and where its block starts")
    func groupEnvironment() {
        #expect(WorkspaceEnvironment.variables(projects: ["my app", "web"]) == ["DRAKKAR_PROJECTS": "my app\nweb"])
        #expect(WorkspaceEnvironment.variables(projects: nil).isEmpty)
        let block = PortBlock(base: 41020, count: 30)
        #expect(WorkspaceEnvironment.variables(groupPorts: block) == ["DRAKKAR_GROUP_PORT_BASE": "41020"])
        #expect(WorkspaceEnvironment.variables(groupPorts: nil).isEmpty)
    }
}
