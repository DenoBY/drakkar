import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarLocalFiles

@Suite("Dates of data files")
struct DataFileDatesTests {
    private struct Moment: Codable, Sendable, Equatable {
        var at: Date
    }

    private enum One: Int, DataFileVersions {
        case v1 = 1
        static let kind = DataFileKind.userData
        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    @Test(
        "A date is UTC to the millisecond, rounded, and reads back as the wire gives it",
        arguments: [
            (0.0, "1970-01-01T00:00:00.000Z"),
            (1_778_307_200.25, "2026-05-09T06:13:20.250Z"),
            (1_778_307_200.9996, "2026-05-09T06:13:21.000Z"),
            (-0.001, "1969-12-31T23:59:59.999Z"),
        ]
    )
    func milliseconds(seconds: Double, text: String) throws {
        #expect(MillisecondDate.text(of: Date(timeIntervalSince1970: seconds)) == text)
        let wire = Date(timeIntervalSince1970: (seconds * 1000).rounded() / 1000)
        #expect(MillisecondDate.date(of: text) == wire)
    }

    @Test("Every millisecond of the wire reads back equal, in its order")
    func everyMillisecond() {
        let start = 1_798_675_200_000
        let dates = (0..<2_000).map { Date(timeIntervalSince1970: Double(start + $0 * 7) / 1000) }
        let read = dates.map { MillisecondDate.date(of: MillisecondDate.text(of: $0)) }
        #expect(read == dates)
        #expect(dates.map(MillisecondDate.text).sorted() == dates.map(MillisecondDate.text))
    }

    @Test("The first and the last date read back, and one past them or not a number is one of them")
    func bounds() {
        for date in [Date.distantPast, .distantFuture] {
            #expect(MillisecondDate.date(of: MillisecondDate.text(of: date)) == date)
        }
        #expect(
            MillisecondDate.date(of: MillisecondDate.text(of: Date(timeIntervalSince1970: 1e300))) == .distantFuture
        )
        #expect(MillisecondDate.date(of: MillisecondDate.text(of: Date(timeIntervalSince1970: -1e300))) == .distantPast)
        #expect(MillisecondDate.date(of: MillisecondDate.text(of: Date(timeIntervalSince1970: .nan))) == .distantPast)
    }

    @Test("A date without a fraction reads, text that is no date makes the file broken")
    func reading() throws {
        let temp = try TempFolder()
        let file = VersionedFile<Moment>(
            url: temp.url.appending(path: "moment.json"),
            versions: One.self,
            coding: .readable.dates(.iso8601Milliseconds)
        )
        _ = try temp.write(#"{"at": "2026-05-09T06:13:20Z", "version": 1}"#, to: "moment.json")
        #expect(file.read().content == Moment(at: Date(timeIntervalSince1970: 1_778_307_200)))
        _ = try temp.write(#"{"at": "yesterday", "version": 1}"#, to: "moment.json")
        guard case .broken = file.read() else { Issue.record("read a word as a date"); return }
    }

    @Test("A step changes the dates at its paths alone, and leaves what is no number")
    func paths() {
        let file: JSONValue = [
            "runs": ["/a.b/c": ["at": 800_000_000.25, "size": 800_000_000], "/d": ["at": nil], "/e": 5],
            "list": [["at": 800_000_000], ["at": "2026-05-09T06:13:20Z"], [:]],
            "at": 800_000_000,
        ]
        let expected: JSONValue = [
            "runs": ["/a.b/c": ["at": "2026-05-09T06:13:20.250Z", "size": 800_000_000], "/d": ["at": nil], "/e": 5],
            "list": [["at": "2026-05-09T06:13:20.000Z"], ["at": "2026-05-09T06:13:20Z"], [:]],
            "at": 800_000_000,
        ]
        #expect(file.datesToISO8601(at: "runs.*.at", "list.*.at", "gone.*.at") == expected)
    }
}
