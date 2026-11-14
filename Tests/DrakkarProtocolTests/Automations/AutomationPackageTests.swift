import DrakkarProtocol
import Foundation
import Testing

/// The key `automation.delete` checks a moved automation by.
struct AutomationPackageTests {
    static let package = AutomationPackage(
        slug: "morning-logs",
        files: [
            .init(path: "PROMPT.md", data: Data("Read the logs.".utf8)),
            .init(path: "automation.json", data: Data("{}".utf8)),
            .init(path: "data/seen.txt", data: Data("1".utf8)),
        ],
        enabled: true,
        enabledAt: Timestamp(rawValue: 1_700_000_000_123),
        schedule: .init(lastRun: Timestamp(rawValue: 1_700_000_100_000), since: nil),
        allowed: "abc",
        runs: [.init(id: UUID(), files: [.init(path: "run.json", data: Data("{}".utf8))])]
    )

    @Test func theKeyOutlivesTheWire() throws {
        let wire = try RPCCoding.encoder.encode(Self.package)
        let back = try RPCCoding.decoder.decode(AutomationPackage.self, from: wire)
        #expect(back.key == Self.package.key)
        #expect(AutomationExport(package: back).key == Self.package.key)
    }

    @Test func everyPartChangesTheKey() {
        let key = Self.package.key
        var changed = Self.package
        changed.files[2].data = Data("2".utf8)
        #expect(changed.key != key)
        changed = Self.package
        changed.files[0].executable = true
        #expect(changed.key != key)
        changed = Self.package
        changed.enabled = false
        #expect(changed.key != key)
        changed = Self.package
        changed.schedule.since = Timestamp(rawValue: 1)
        #expect(changed.key != key)
        changed = Self.package
        changed.allowed = nil
        #expect(changed.key != key)
        changed = Self.package
        changed.runs = []
        #expect(changed.key != key)
        // A path and its bytes cannot trade places: each field goes with its length.
        changed = Self.package
        changed.files[0].path = "PROMPT.m"
        changed.files[0].data = Data("dRead the logs.".utf8)
        #expect(changed.key != key)
    }

    @Test func itsSizeIsItsFiles() {
        #expect(Self.package.byteCount == 14 + 2 + 1 + 2)
    }
}
