import DrakkarHost
import Testing

struct HostLogLineTests {
    private static let minsk: @Sendable (Int64) -> Int = { _ in 3 * 3600 }
    private static let utc: @Sendable (Int64) -> Int = { _ in 0 }

    private func shown(_ line: String, utcOffset: (Int64) -> Int = minsk) -> String {
        HostLogLine.shown(Array(line.utf8), utcOffset: utcOffset)
    }

    @Test func anErrorIsItsTimeOnTheViewersClockItsLevelAndMessageInRed() {
        let line = """
            {"label":"drakkar-host","level":"error","message":"A client connection broke: timedOut",\
            "metadata":{"pid":"15079","process":"daemon"},"time":"2026-11-13T18:06:41.651Z"}
            """
        #expect(shown(line) == "21:06:41  \u{1B}[31merror    A client connection broke: timedOut\u{1B}[0m")
    }

    @Test func aWarningIsYellowAndInfoKeepsTheTerminalsColour() {
        let warning = #"{"level":"warning","message":"Slow","time":"2026-11-13T00:00:05Z"}"#
        let info = #"{"level":"info","message":"Started","time":"2026-11-13T09:30:00.000Z"}"#
        #expect(shown(warning, utcOffset: Self.utc) == "00:00:05  \u{1B}[33mwarning  Slow\u{1B}[0m")
        #expect(shown(info, utcOffset: Self.utc) == "09:30:00  info     Started")
    }

    @Test func aProcessOtherThanTheDaemonNamesItself() {
        let line = #"{"level":"info","message":"Ended","metadata":{"process":"session"},"time":"2026-11-13T10:00:00Z"}"#
        #expect(shown(line, utcOffset: Self.utc) == "10:00:00  info     session: Ended")
    }

    @Test func theViewersClockMayBeOnAnotherDay() {
        let line = #"{"level":"info","message":"Late","time":"2026-11-13T22:30:00Z"}"#
        let early = #"{"level":"info","message":"Early","time":"2026-11-13T01:15:00Z"}"#
        #expect(shown(line).hasPrefix("01:30:00  "))
        #expect(shown(early, utcOffset: { _ in -5 * 3600 }).hasPrefix("20:15:00  "))
    }

    @Test func theOffsetIsTheOneAtTheLinesMoment() {
        // 2026-03-29T01:00:00Z, when Berlin moves to summer time.
        let change: Int64 = 1_774_746_000
        let berlin: (Int64) -> Int = { $0 < change ? 3600 : 7200 }
        let before = #"{"level":"info","message":"a","time":"2026-03-29T00:59:59Z"}"#
        let after = #"{"level":"info","message":"b","time":"2026-03-29T01:00:00Z"}"#
        #expect(shown(before, utcOffset: berlin).hasPrefix("01:59:59  "))
        #expect(shown(after, utcOffset: berlin).hasPrefix("03:00:00  "))
    }

    @Test(arguments: [
        ("1970-01-01T00:00:00Z", Int64(0)),
        ("2000-02-29T12:00:00.5Z", Int64(951_825_600)),
        ("2026-11-13T18:06:41.651Z", Int64(1_794_593_201)),
    ])
    func theTimeIsReadAsUTC(time: String, seconds: Int64) {
        #expect(HostLogLine.secondsSince1970(time) == seconds)
    }

    @Test(arguments: [
        "not json at all",
        "drakkar-host: log file: open failed",
        #"{"level":"info","message":"no time"}"#,
        #"{"level":"info","message":"local","time":"2026-11-13T18:06:41+03:00"}"#,
        #"{"broken": "#,
        "",
    ])
    func aLineThatIsNotTheHostsIsShownAsItIs(line: String) {
        #expect(shown(line) == line)
    }

    @Test func aMessageCannotDriveTheTerminal() {
        let line = #"{"level":"info","message":"a\u001b[2Jb\tc\nd","time":"2026-11-13T00:00:00Z"}"#
        #expect(shown(line, utcOffset: Self.utc) == "00:00:00  info     a\u{FFFD}[2Jb\tc\nd")
    }
}
