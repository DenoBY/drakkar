#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import Foundation
    import Synchronization
    import Testing

    /// The agent's end of one ask.
    package final class FakeAskDelivery: Sendable {
        private struct State {
            var answers: [PendingAskAnswer] = []
            var releases = 0
        }

        private let state = Mutex(State())
        private let takes: Bool
        private let goesOnInSilence: Bool
        package let gate: Latch

        package init(takes: Bool = true, isHeld: Bool = false, goesOnInSilence: Bool = false) {
            self.takes = takes
            self.goesOnInSilence = goesOnInSilence
            gate = Latch(isOpen: !isHeld)
        }

        package var answers: [PendingAskAnswer] { state.withLock { $0.answers } }
        package var releases: Int { state.withLock { $0.releases } }

        package var delivery: PendingAskDelivery {
            PendingAskDelivery(goesOnInSilence: goesOnInSilence) { answer in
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
        private let seen = Mutex<[AgentViewParams]>([])

        package init() {
            (news, teller) = AsyncStream.makeStream(of: PendingAskNews.self)
        }

        package var answerable: [Bool] { told.withLock { $0 } }

        package func setAnswerable(_ isAnswerable: Bool) { told.withLock { $0.append(isAnswerable) } }

        package var views: [AgentViewParams] { seen.withLock { $0 } }

        package func take(_ view: AgentViewParams) { seen.withLock { $0.append(view) } }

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

    package final class ToldAsks: Sendable {
        package struct Appeared: Sendable {
            package let ask: PendingAsk
            package let delivery: PendingAskDelivery
        }

        private let news = Mutex<[PendingAskNews]>([])
        private let reading = Mutex<Task<Void, Never>?>(nil)

        package init(of source: any PendingAskSource) {
            let told = source.news
            reading.withLock {
                $0 = Task { [weak self] in
                    for await one in told { self?.news.withLock { $0.append(one) } }
                }
            }
        }

        deinit { reading.withLock(\.self)?.cancel() }

        package var appeared: [Appeared] {
            news.withLock(\.self).compactMap {
                if case .appeared(let ask, let delivery) = $0 { Appeared(ask: ask, delivery: delivery) } else { nil }
            }
        }

        package var closed: [PendingAsk.ID] {
            news.withLock(\.self).compactMap { if case .closed(let id) = $0 { id } else { nil } }
        }

        package func ask(_ place: Int = 0) async throws -> Appeared {
            try #require(await eventuallyRead { self.appeared.dropFirst(place).first }, "No ask \(place)")
        }
    }
#endif
