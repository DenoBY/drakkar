import DrakkarProtocol
import Testing

struct OutboundQueueTests {
    func chunk(_ stream: UInt32, _ size: Int, epoch: UInt32 = 0, flags: DataFlags = []) -> DataChunk {
        DataChunk(
            stream: stream,
            epoch: epoch,
            offset: 0,
            flags: flags,
            bytes: Array(repeating: UInt8(stream), count: size)
        )
    }

    func drain(_ queue: inout OutboundQueue, _ window: inout AdaptiveWindow, at now: Duration = .zero) -> [Frame] {
        var frames: [Frame] = []
        while let frame = queue.next(window: &window, at: now) {
            frames.append(frame)
        }
        return frames
    }

    @Test func inputThenControlThenSnapshotsThenData() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        let rpc = Frame.rpc(Array("{}".utf8))
        queue.enqueue(.data(chunk(1, 10)), at: .zero)
        queue.enqueue(.data(chunk(2, 10, flags: .snapshot)), at: .zero)
        queue.enqueue(rpc, at: .zero)
        queue.enqueue(.data(chunk(3, 1, flags: .input)), at: .zero)
        #expect(
            drain(&queue, &window) == [
                .data(chunk(3, 1, flags: .input)), rpc, .data(chunk(2, 10, flags: .snapshot)), .data(chunk(1, 10)),
            ]
        )
    }

    /// As a server's panes attach again: a pane's history of 1 MiB, and what was typed in another.
    @Test func snapshotOfAPaneLetsTheEchoOfAnotherBy() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        let piece = 32 * 1024
        for _ in 0..<32 {
            queue.enqueue(.data(chunk(1, piece, epoch: 1, flags: .snapshot)), at: .zero)
        }
        queue.enqueue(.data(chunk(1, 10, epoch: 1)), at: .zero)
        queue.enqueue(.data(chunk(2, 1)), at: .zero)
        var order: [UInt32] = []
        var bytes = 0
        while let frame = queue.next(window: &window, at: .zero) {
            guard case .data(let sent) = frame else { continue }
            order.append(sent.stream)
            bytes += sent.bytes.count
            _ = window.credited(UInt64(bytes), at: .zero)
        }
        #expect(order.prefix(2) == [1, 2])
        #expect(order.count == 34)
        #expect(bytes == 32 * piece + 10 + 1)
    }

    @Test func dataOfAStreamWaitsForItsOwnSnapshotWhileOthersTakeTurns() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        for size in [100, 101] {
            queue.enqueue(.data(chunk(1, size, epoch: 1, flags: .snapshot)), at: .zero)
        }
        queue.enqueue(.data(chunk(1, 7, epoch: 1)), at: .zero)
        for stream: UInt32 in [2, 2, 3] { queue.enqueue(.data(chunk(stream, 1)), at: .zero) }
        let expected: [Frame] = [
            .data(chunk(1, 100, epoch: 1, flags: .snapshot)), .data(chunk(2, 1)),
            .data(chunk(1, 101, epoch: 1, flags: .snapshot)), .data(chunk(3, 1)),
            .data(chunk(1, 7, epoch: 1)), .data(chunk(2, 1)),
        ]
        #expect(drain(&queue, &window) == expected)
    }

    @Test func rpcOvertakesDataTheWindowHoldsBack() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        for _ in 0..<10 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        let sent = drain(&queue, &window)
        #expect(sent.count == 2)
        #expect(window.inFlight == 64 * 1024)
        let rpc = Frame.rpc(Array("{}".utf8))
        queue.enqueue(rpc, at: .zero)
        #expect(drain(&queue, &window) == [rpc])
        _ = window.credited(32 * 1024, at: .milliseconds(10))
        #expect(drain(&queue, &window).count == 1)
    }

    @Test func inputIsNeverHeldOrCounted() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        for _ in 0..<3 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        _ = drain(&queue, &window)
        queue.enqueue(.data(chunk(9, 4, flags: .input)), at: .zero)
        #expect(drain(&queue, &window) == [.data(chunk(9, 4, flags: .input))])
        #expect(window.inFlight == 64 * 1024)
    }

    @Test func streamsTakeTurns() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        for stream: UInt32 in [1, 1, 1, 2, 2] {
            queue.enqueue(.data(chunk(stream, 100)), at: .zero)
        }
        let order = drain(&queue, &window).compactMap { frame -> UInt32? in
            if case .data(let chunk) = frame { chunk.stream } else { nil }
        }
        #expect(order == [1, 2, 1, 2, 1])
    }

    @Test func laggingTerminalDropsItsDataForASnapshot() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLagging)
        queue.open(2, policy: .reliable)
        for _ in 0..<6 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
            queue.enqueue(.data(chunk(2, 32 * 1024)), at: .zero)
        }
        #expect(queue.dropLagging(windowSize: window.size, at: .zero) == [1])
        #expect(queue.queuedDataBytes == 6 * 32 * 1024)
        // Until the newer epoch, the stream's DATA waits for nothing: it is covered by the snapshot.
        queue.enqueue(.data(chunk(1, 100)), at: .zero)
        #expect(queue.queuedDataBytes == 6 * 32 * 1024)
        queue.enqueue(.data(chunk(1, 500, epoch: 1, flags: .snapshot)), at: .zero)
        queue.enqueue(.data(chunk(1, 100, epoch: 1)), at: .zero)
        let frames = drain(&queue, &window)
        #expect(frames.first == .data(chunk(1, 500, epoch: 1, flags: .snapshot)))
        #expect(queue.dropLagging(windowSize: window.size, at: .zero).isEmpty)
    }

    @Test func oldChunkCountsAsLagging() {
        var queue = OutboundQueue(lagAge: .seconds(1))
        queue.open(1, policy: .dropsWhenLagging)
        queue.enqueue(.data(chunk(1, 10)), at: .zero)
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .milliseconds(1000)).isEmpty)
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .milliseconds(1001)) == [1])
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .seconds(5)).isEmpty)
    }

    @Test func reliableStreamWaitsHoweverLong() {
        var queue = OutboundQueue()
        for _ in 0..<10 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .seconds(60)).isEmpty)
        #expect(queue.queuedDataBytes == 10 * 32 * 1024)
    }

    @Test func newerEpochReplacesOlderChunksAndStaleOnesDrop() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.enqueue(.data(chunk(1, 10, epoch: 2)), at: .zero)
        queue.enqueue(.data(chunk(1, 20, epoch: 3, flags: .snapshot)), at: .zero)
        queue.enqueue(.data(chunk(1, 30, epoch: 2)), at: .zero)
        #expect(drain(&queue, &window) == [.data(chunk(1, 20, epoch: 3, flags: .snapshot))])
    }

    @Test func endSurvivesALagDrop() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLagging)
        for _ in 0..<4 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .zero) == [1])
        #expect(drain(&queue, &window) == [.data(chunk(1, 0, flags: .end))])
    }

    @Test func lastScreenGoesToAClientOnlyAfterADrop() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLagging)
        queue.enqueue(.data(chunk(1, 10)), at: .zero)
        queue.enqueue(.data(chunk(1, 5, epoch: 1, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        #expect(drain(&queue, &window) == [.data(chunk(1, 10)), .data(chunk(1, 0, flags: .end))])
    }

    @Test func dropBeforeTheEndSendsTheLastScreenThenTheEndInItsEpoch() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLagging)
        for _ in 0..<4 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        queue.enqueue(.data(chunk(1, 5, epoch: 1, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 6, epoch: 1, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        // The queue answers the drop itself: the program is gone, nobody would send a snapshot.
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .zero).isEmpty)
        #expect(
            drain(&queue, &window) == [
                .data(chunk(1, 5, epoch: 1, flags: .snapshot)), .data(chunk(1, 6, epoch: 1, flags: .snapshot)),
                .data(chunk(1, 0, epoch: 1, flags: .end)),
            ]
        )
    }

    @Test func lastScreenAfterADropIsTheSnapshotItWaitsFor() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLagging)
        for _ in 0..<4 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .zero) == [1])
        queue.enqueue(.data(chunk(1, 5, epoch: 2, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 6, epoch: 2, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        #expect(
            drain(&queue, &window) == [
                .data(chunk(1, 5, epoch: 2, flags: .snapshot)), .data(chunk(1, 6, epoch: 2, flags: .snapshot)),
                .data(chunk(1, 0, epoch: 2, flags: .end)),
            ]
        )
    }

    @Test func relayGetsTheLastScreenAsItIs() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLaggingToRelay)
        let screen = chunk(1, 5, epoch: 1, flags: [.snapshot, .lastScreen])
        queue.enqueue(.data(chunk(1, 10)), at: .zero)
        queue.enqueue(.data(screen), at: .zero)
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        #expect(drain(&queue, &window) == [.data(chunk(1, 10)), .data(screen), .data(chunk(1, 0, flags: .end))])
    }

    @Test func relayWhoseDataDropsGetsTheLastScreenAsASnapshot() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.open(1, policy: .dropsWhenLaggingToRelay)
        for _ in 0..<4 {
            queue.enqueue(.data(chunk(1, 32 * 1024)), at: .zero)
        }
        queue.enqueue(.data(chunk(1, 5, epoch: 1, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .zero).isEmpty)
        #expect(
            drain(&queue, &window) == [
                .data(chunk(1, 5, epoch: 1, flags: .snapshot)), .data(chunk(1, 0, epoch: 1, flags: .end)),
            ]
        )
    }

    @Test func endAndLastScreenAloneAreNotLagging() {
        var queue = OutboundQueue(lagAge: .seconds(1))
        queue.open(1, policy: .dropsWhenLaggingToRelay)
        queue.enqueue(.data(chunk(1, 5, epoch: 1, flags: [.snapshot, .lastScreen])), at: .zero)
        queue.enqueue(.data(chunk(1, 0, flags: .end)), at: .zero)
        // Nothing would be lost: they wait for credits, however long.
        #expect(queue.dropLagging(windowSize: 64 * 1024, at: .seconds(5)).isEmpty)
    }

    @Test func forgottenStreamSendsNothing() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.enqueue(.data(chunk(1, 10)), at: .zero)
        queue.enqueue(.data(chunk(1, 10, flags: .snapshot)), at: .zero)
        queue.forget(1)
        #expect(drain(&queue, &window).isEmpty)
    }

    @Test func newerCreditReplacesTheQueuedOne() {
        var queue = OutboundQueue()
        var window = AdaptiveWindow()
        queue.enqueue(.credit(Credit(consumed: 10)), at: .zero)
        queue.enqueue(.rpc(Array("{}".utf8)), at: .zero)
        queue.enqueue(.credit(Credit(consumed: 30)), at: .zero)
        #expect(drain(&queue, &window) == [.rpc(Array("{}".utf8)), .credit(Credit(consumed: 30))])
    }

    @Test func controlFramesPastTheirBoundOverloadTheQueue() {
        var queue = OutboundQueue()
        let rpc = Frame.rpc(Array(repeating: 0x20, count: Frame.maximumRPCBytes))
        // Checked without `#expect` on the queue itself, whose description would be megabytes.
        var overloadedEarly = false
        for _ in 0..<(OutboundQueue.maximumControlBytes / rpc.encodedCount) {
            queue.enqueue(rpc, at: .zero)
            overloadedEarly = overloadedEarly || queue.isOverloaded
        }
        #expect(!overloadedEarly)
        queue.enqueue(rpc, at: .zero)
        let overloaded = queue.isOverloaded
        #expect(overloaded)
        var window = AdaptiveWindow()
        _ = queue.next(window: &window, at: .zero)
        let relieved = !queue.isOverloaded
        #expect(relieved)
    }
}
