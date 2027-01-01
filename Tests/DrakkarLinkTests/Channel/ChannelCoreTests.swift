import Testing

@testable import DrakkarLink

struct ChannelCoreTests {
    private func messages(_ count: Int, from core: inout ChannelCore) throws -> [[UInt8]] {
        try (1...count).map { index in
            _ = core.offer([UInt8(index)])
            return try required(core.next(at: .seconds(index)))
        }
    }

    @Test
    func everyChangedByteIsRefused() throws {
        let (phone, machine) = try pairOfCores()
        var sender = phone
        let sealed = try messages(1, from: &sender)[0]
        for index in sealed.indices {
            var changed = sealed
            changed[index] ^= 1
            var receiver = machine
            #expect(throws: ChannelEnd.broken) { try receiver.receive(changed, at: .zero) }
            #expect(throws: ChannelEnd.broken) { try receiver.receive(sealed, at: .zero) }
        }
    }

    @Test
    func repeatedMovedSkippedAndCutMessagesAreRefused() throws {
        let (phone, machine) = try pairOfCores()
        var sender = phone
        let sealed = try messages(3, from: &sender)

        var inOrder = machine
        #expect(try sealed.map { try inOrder.receive($0, at: .zero) } == [[1], [2], [3]])

        var repeated = machine
        _ = try repeated.receive(sealed[0], at: .zero)
        #expect(throws: ChannelEnd.broken) { try repeated.receive(sealed[0], at: .zero) }

        var moved = machine
        #expect(throws: ChannelEnd.broken) { try moved.receive(sealed[1], at: .zero) }

        var skipped = machine
        _ = try skipped.receive(sealed[0], at: .zero)
        #expect(throws: ChannelEnd.broken) { try skipped.receive(sealed[2], at: .zero) }

        for length in 0..<sealed[0].count {
            var cut = machine
            #expect(throws: ChannelEnd.broken) { try cut.receive(Array(sealed[0].prefix(length)), at: .zero) }
        }

        var reflected = sender
        #expect(throws: ChannelEnd.broken) { try reflected.receive(sealed[0], at: .zero) }
    }

    @Test(arguments: [[], [0], [1], [1] + pattern(7), [1] + pattern(9), [2, 1], [0] + pattern(60 * 1024 + 1)])
    func messageThatSaysNothingKnownIsRefused(text: [UInt8]) {
        #expect(throws: ChannelEnd.broken) { try ChannelMessage(text) }
    }

    @Test
    func reportHasAFixedForm() throws {
        #expect(ChannelMessage.received(0x0102_0304_0506_0708).text == [1, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(try ChannelMessage([1, 1, 2, 3, 4, 5, 6, 7, 8]) == .received(0x0102_0304_0506_0708))
    }

    @Test
    func noMoreThanTheWindowIsOnItsWay() throws {
        var (sender, receiver) = try pairOfCores()
        let bytes = pattern(2 * 1024 * 1024)
        _ = sender.offer(bytes)
        var onTheirWay: [[UInt8]] = []
        while let message = try sender.next(at: .zero) { onTheirWay.append(message) }
        #expect(onTheirWay.count == ChannelCore.window / ChannelMessage.mostBytes)

        var arrived: [UInt8] = []
        var unreported = 0
        while !onTheirWay.isEmpty {
            arrived += try receiver.receive(onTheirWay.removeFirst(), at: .zero) ?? []
            unreported += ChannelMessage.mostBytes
            guard let report = try receiver.next(at: .zero) else { continue }
            #expect(unreported >= ChannelCore.reportStep)
            unreported = 0
            #expect(try sender.receive(report, at: .zero) == nil)
            while let message = try sender.next(at: .zero) { onTheirWay.append(message) }
            #expect(onTheirWay.count * ChannelMessage.mostBytes <= ChannelCore.window)
            if let message = try sender.next(at: .seconds(1)) { onTheirWay.append(message) }
        }
        #expect(arrived == bytes)
    }

    @Test
    func reportOfWhatWasNotSentOrLessThanBeforeIsRefused() throws {
        let key = CipherKey(leading: Array(repeating: 2, count: 32))
        func reports(_ counts: UInt64...) throws -> [[UInt8]] {
            var cipher = CipherState(key: key, cryptography: cryptography)
            return try counts.map { try cipher.encrypt(ChannelMessage.received($0).text) }
        }
        var (sender, _) = try pairOfCores()
        _ = sender.offer(pattern(100))
        _ = try sender.next(at: .zero)

        var fair = sender
        for report in try reports(0, 60, 60, 100) { #expect(try fair.receive(report, at: .zero) == nil) }

        var ahead = sender
        #expect(throws: ChannelEnd.broken) { try ahead.receive(try reports(101)[0], at: .zero) }

        var backwards = sender
        let falling = try reports(60, 59)
        _ = try backwards.receive(falling[0], at: .zero)
        #expect(throws: ChannelEnd.broken) { try backwards.receive(falling[1], at: .zero) }
    }

    @Test
    func callerWaitsOnlyWhileMoreThanAMessageIsUnsent() throws {
        var (sender, _) = try pairOfCores()
        let first = sender.offer(pattern(ChannelMessage.mostBytes))
        #expect(sender.hasRoom(after: first))
        let second = sender.offer([1])
        #expect(!sender.hasRoom(after: second))
        _ = try sender.next(at: .zero)
        #expect(sender.hasRoom(after: second))
    }

    /// The spare of small messages, all sent four milliseconds apart.
    private func spendSpare(of sender: inout ChannelCore, from start: Duration = .zero) throws -> [[UInt8]] {
        try (0..<ChannelCore.spareMessages).map { index in
            _ = sender.offer([1])
            return try required(sender.next(at: start + .milliseconds(4 * index)))
        }
    }

    @Test
    func fewSmallWritesDoNotWaitForEachOther() throws {
        var (sender, receiver) = try pairOfCores()
        for index in 0..<3 {
            let now: Duration = .milliseconds(5 * index)
            _ = sender.offer([UInt8(index)])
            #expect(sender.readiness(at: now) == .now)
            #expect(try receiver.receive(required(sender.next(at: now)), at: now) == [UInt8(index)])
        }
    }

    @Test
    func piecesThatComeTogetherGoTogether() throws {
        var (sender, receiver) = try pairOfCores()
        _ = sender.offer([1])
        #expect(try receiver.receive(required(sender.next(at: .zero)), at: .zero) == [1])
        _ = sender.offer([2])
        #expect(sender.readiness(at: .milliseconds(1)) == .at(.milliseconds(4)))
        #expect(try sender.next(at: .milliseconds(3)) == nil)
        _ = sender.offer([3])
        #expect(try receiver.receive(required(sender.next(at: .milliseconds(4))), at: .zero) == [2, 3])
        #expect(sender.readiness(at: .milliseconds(4)) == .nothing)
    }

    @Test
    func smallWritesGatherOnceTheSpareIsSpent() throws {
        var (sender, receiver) = try pairOfCores()
        for sealed in try spendSpare(of: &sender) { _ = try receiver.receive(sealed, at: .zero) }
        _ = sender.offer([2])
        #expect(sender.readiness(at: .milliseconds(32)) == .at(.milliseconds(50)))
        #expect(try sender.next(at: .milliseconds(49)) == nil)
        _ = sender.offer([3])
        let gathered = try required(sender.next(at: .milliseconds(50)))
        #expect(try receiver.receive(gathered, at: .zero) == [2, 3])
        _ = sender.offer([4])
        #expect(sender.readiness(at: .milliseconds(54)) == .at(.milliseconds(100)))
    }

    @Test
    func streamOfSmallWritesKeepsToTwentyMessagesASecond() throws {
        var (sender, _) = try pairOfCores()
        var count = 0
        for millisecond in 0...10_000 {
            let now: Duration = .milliseconds(millisecond)
            _ = sender.offer([1])
            if try sender.next(at: now) != nil { count += 1 }
        }
        #expect((200...208).contains(count))
    }

    @Test
    func quietMakesTheSpareWholeAgain() throws {
        var (sender, _) = try pairOfCores()
        _ = try spendSpare(of: &sender)
        _ = try spendSpare(of: &sender, from: .milliseconds(400))
    }

    @Test
    func smallWriteAfterALongFloodWaitsNoLongerThanBefore() throws {
        var (sender, _) = try pairOfCores()
        for _ in 0..<8 {
            _ = sender.offer(pattern(ChannelMessage.mostBytes))
            _ = try required(sender.next(at: .zero))
        }
        _ = sender.offer([1])
        #expect(sender.readiness(at: .zero) == .at(.milliseconds(50)))
    }

    @Test
    func wholeMessageAndAReportDoNotWait() throws {
        var (sender, receiver) = try pairOfCores()
        for _ in 0..<3 {
            _ = sender.offer(pattern(ChannelMessage.mostBytes))
            _ = try receiver.receive(required(sender.next(at: .zero)), at: .zero)
        }
        _ = receiver.offer([1])
        #expect(try sender.receive(required(receiver.next(at: .zero)), at: .zero) == nil)
        #expect(try sender.receive(required(receiver.next(at: .zero)), at: .zero) == [1])
    }

    @Test
    func closedChannelDoesNotGather() throws {
        var (sender, _) = try pairOfCores()
        _ = sender.offer([1])
        _ = try sender.next(at: .zero)
        _ = sender.offer([2])
        sender.close(at: .milliseconds(1))
        #expect(!sender.isDrained)
        #expect(try sender.next(at: .milliseconds(1)) != nil)
        #expect(sender.isDrained)
    }

    @Test
    func dayOldChannelEndsAtTheNextMessageEitherWay() throws {
        var (sender, receiver) = try pairOfCores(at: .seconds(100))
        let day: Duration = .seconds(24 * 60 * 60 + 100)
        _ = sender.offer([1])
        let last = try required(sender.next(at: day - .seconds(1)))
        var late = receiver
        #expect(try receiver.receive(last, at: day - .seconds(1)) == [1])
        #expect(throws: ChannelEnd.expired) { try late.receive(last, at: day) }

        #expect(try sender.next(at: day) == nil)
        _ = sender.offer([2])
        #expect(throws: ChannelEnd.expired) { try sender.next(at: day) }
    }
}
