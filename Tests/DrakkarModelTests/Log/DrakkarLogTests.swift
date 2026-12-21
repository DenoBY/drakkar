import DrakkarModel
import Synchronization
import Testing

struct DrakkarLogTests {
    private enum Sample: Error {
        case plain
        case withPath(String)
    }

    private struct Worded: Error, CustomStringConvertible {
        var description: String { "could not read /Users/someone/file" }
    }

    /// Keeps what it is given, from `lowest` on.
    private final class Kept: LogBackend {
        let lowest: LogLevel
        let records = Mutex<[LogRecord]>([])

        init(from lowest: LogLevel = .info) {
            self.lowest = lowest
        }

        func accepts(_ level: LogLevel, in category: LogCategory) -> Bool {
            level >= lowest
        }

        func write(_ record: LogRecord) {
            records.withLock { $0.append(record) }
        }
    }

    @Test func anErrorsTypeAndCaseAreItsKindAndNeverItsValues() {
        #expect(LogErrorKind.of(Sample.plain) == "Sample.plain")
        #expect(LogErrorKind.of(Sample.withPath("/Users/someone")) == "Sample.withPath")
        #expect(!LogErrorKind.of(Worded()).contains("/Users"))
        #expect(LogErrorKind.of(Worded()).hasPrefix("Worded "))
    }

    @Test func aConnectionFailureLogsItsCauseAndKeepsItsReasonInTheDetail() {
        let kept = Kept()
        let log = DrakkarLog(.automations, backend: kept)
        let failure = ConnectionFailure(
            .timedOut(seconds: 15),
            detail: "Timed out: 10.0.0.2:22 did not answer in 15 s."
        )
        log.error("A connection call failed", error: failure, context: "primrose.app")
        let record = kept.records.withLock { $0 }.first
        #expect(record?.message == "A connection call failed: ConnectionFailure.timedOut")
        #expect(record?.detail == "primrose.app: Timed out after 15 s: Timed out: 10.0.0.2:22 did not answer in 15 s.")
        // Its few words may come from a server's stderr: they stay out of the message.
        let other = ConnectionFailure(.other("Couldn't sign in"), detail: "Could not sign in to deploy@10.0.0.2.")
        #expect(LogErrorKind.of(other) == "ConnectionFailure.other")
    }

    @Test func anErrorGoesWithItsKindInTheMessageAndItsWordsInTheDetail() {
        let kept = Kept()
        let log = DrakkarLog(.git, backend: kept)
        log.error("Reading refs failed", error: Sample.withPath("/Users/someone/repo"), context: "repo")
        let record = kept.records.withLock { $0 }.first
        #expect(record?.level == .error)
        #expect(record?.category == .git)
        #expect(record?.message == "Reading refs failed: Sample.withPath")
        #expect(record?.detail == #"repo: withPath("/Users/someone/repo")"#)
    }

    @Test func anErrorToldElsewhereIsWrittenAsTheErrorItself() {
        let kept = Kept()
        let log = DrakkarLog(.hooks, backend: kept)
        let error = Sample.withPath("/Users/someone/repo")
        log.error("Reading refs failed", error: error, context: "repo")
        log.error("Reading refs failed", logged: LoggedError(error), context: "repo")
        let records = kept.records.withLock { $0 }
        #expect(records.count == 2)
        #expect(records.first == records.last)
        #expect(LoggedError(error) == LoggedError(Sample.withPath("/Users/someone/repo")))
    }

    @Test func aDebugLineNotWantedIsNeverMade() {
        let kept = Kept(from: .info)
        let made = Mutex(false)
        DrakkarLog(.terminal, backend: kept).debug(
            {
                made.withLock { $0 = true }
                return "made"
            }()
        )
        #expect(!made.withLock { $0 })
        #expect(kept.records.withLock { $0 }.isEmpty)
    }

    @Test func anotherCategoryKeepsTheBackend() {
        let kept = Kept()
        DrakkarLog(.host, backend: kept).in(.git).notice("Moved")
        #expect(kept.records.withLock { $0 } == [LogRecord(level: .notice, category: .git, message: "Moved")])
    }

    @Test func theCategoriesAndLevelsAreTheOnesTheFilesName() {
        #expect(LogCategory.allCases.count == 15)
        #expect(Set(LogCategory.allCases.map(\.rawValue)).count == LogCategory.allCases.count)
        #expect(LogCategory.allCases.allSatisfy { $0.rawValue.allSatisfy(\.isLowercase) })
        #expect(LogLevel.allCases.map(\.fileName) == ["debug", "info", "notice", "error", "critical"])
        #expect(LogLevel.allCases == LogLevel.allCases.sorted())
    }
}
