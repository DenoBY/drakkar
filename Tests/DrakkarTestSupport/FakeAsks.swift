#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import Foundation
    import Synchronization

    /// The agent's end of one ask.
    package final class FakeAskDelivery: Sendable {
        private struct State {
            var answers: [PendingAskAnswer] = []
            var releases = 0
        }

        private let state = Mutex(State())
        private let takes: Bool
        package let gate: Latch

        package init(takes: Bool = true, isHeld: Bool = false) {
            self.takes = takes
            gate = Latch(isOpen: !isHeld)
        }

        package var answers: [PendingAskAnswer] { state.withLock { $0.answers } }
        package var releases: Int { state.withLock { $0.releases } }

        package var delivery: PendingAskDelivery {
            PendingAskDelivery { answer in
                self.state.withLock { $0.answers.append(answer) }
                await self.gate.wait()
                return self.takes
            } release: {
                self.state.withLock { $0.releases += 1 }
            }
        }
    }

    /// Asks a test tells in place of an agent's own server, and what the engine told it.
    package final class FakeAskSource: PendingAskSource {
        package let news: AsyncStream<PendingAskNews>
        private let teller: AsyncStream<PendingAskNews>.Continuation
        private let told = Mutex<[Bool]>([])

        package init() {
            (news, teller) = AsyncStream.makeStream(of: PendingAskNews.self)
        }

        package var answerable: [Bool] { told.withLock { $0 } }

        package func setAnswerable(_ isAnswerable: Bool) { told.withLock { $0.append(isAnswerable) } }

        package func tell(_ ask: PendingAsk, to delivery: FakeAskDelivery) {
            teller.yield(.appeared(ask, delivery.delivery))
        }

        package func close(_ id: PendingAsk.ID) { teller.yield(.closed(id)) }
    }

    /// Reads any hook as the ask given; its output is the answer's kind.
    package final class FakeAskHookReader: PendingAskHookReader {
        package let closed: AsyncStream<PendingAsk.ID>
        private let closer: AsyncStream<PendingAsk.ID>.Continuation
        private let ask: PendingAsk
        private let reads = Mutex(0)
        package let gate = Latch(isOpen: true)

        package init(_ ask: PendingAsk) {
            self.ask = ask
            (closed, closer) = AsyncStream.makeStream(of: PendingAsk.ID.self)
        }

        package var readCount: Int { reads.withLock { $0 } }

        package func close(_ id: PendingAsk.ID) { closer.yield(id) }

        package func read(_ request: HookRequest, receivedAt: Date) async -> PendingAskHook? {
            reads.withLock { $0 += 1 }
            await gate.wait()
            return PendingAskHook(ask: ask) { Array($0.kind.rawValue.utf8) }
        }
    }
#endif
