import DrakkarModel
import Testing

struct ProcessInputTests {
    @Test("Writes reach the runner in order and return once it took them; a close gives what came before it first")
    func ordered() async {
        let input = ProcessInput()
        let writer = Task {
            await input.write([1])
            await input.write([2, 3])
            input.close()
        }
        var taken: [[UInt8]] = []
        while let piece = await input.next() {
            taken.append(piece.bytes)
            piece.done()
        }
        await writer.value
        #expect(taken == [[1], [2, 3]])
    }

    @Test("Ending the input of a program that is gone lets its writer go, whether it wrote before or after")
    func endReleasesWriters() async {
        let input = ProcessInput()
        // The runner never takes it: the program is gone.
        let writer = Task { await input.write([1]) }
        input.end()
        await writer.value
        await input.write([2])
        let next = await input.next()
        #expect(next == nil)
    }
}
