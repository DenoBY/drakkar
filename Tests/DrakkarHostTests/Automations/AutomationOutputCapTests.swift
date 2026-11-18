import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A run's `output.log`: whole while the run goes, up to a ceiling, then its last megabyte once it ended.
struct AutomationOutputCapTests {
    let folder: TempFolder
    let runs: AutomationRunStore
    let run = AutomationRun(id: UUID(), automationID: UUID(), status: .running, startedAt: Date())

    init() throws {
        folder = try TempFolder()
        runs = AutomationRunStore(folder: folder.url)
        try runs.write(run)
        try runs.createOutput(of: run)
    }

    private var file: Data {
        FileManager.default.contents(atPath: runs.outputFile(of: run).path(percentEncoded: false)) ?? Data()
    }

    @Test func aRunThatPrintedLittleKeepsAllOfIt() {
        runs.appendOutput(Data("short\n".utf8), of: run)
        runs.keepLastOutput(of: run, last: Data("short\n".utf8), total: 6)
        #expect(file == Data("short\n".utf8))
    }

    @Test func anEndedRunKeepsItsLastMegabyteFromAWholeLine() throws {
        let line = Data((String(repeating: "x", count: 99) + "\n").utf8)
        var printed = Data()
        for _ in 0..<30_000 { printed += line }
        printed += Data("the end\n".utf8)
        runs.appendOutput(printed, of: run)
        runs.keepLastOutput(of: run, last: printed.suffix(2 * AutomationRunStore.keptOutputBytes), total: printed.count)
        let kept = file
        let text = try #require(String(bytes: kept, encoding: .utf8))
        #expect(kept.count <= AutomationRunStore.keptOutputBytes + 100)
        #expect(text.hasPrefix("… the first "))
        #expect(text.hasSuffix("x\nthe end\n"))
        // After the note, whole lines.
        #expect(text.split(separator: "\n").dropFirst().dropLast().allSatisfy { $0.count == 99 })
        let mode = try FileManager.default.attributesOfItem(
            atPath: runs.outputFile(of: run).path(percentEncoded: false)
        )
        #expect(mode[.posixPermissions] as? Int == 0o600)
    }

    @Test func theFileTakesNoMorePastTheCeilingWhileTheRunGoes() {
        let piece = Data(repeating: UInt8(ascii: "y"), count: 1024 * 1024)
        for _ in 0..<(AutomationRunStore.liveOutputBytes / piece.count + 3) {
            runs.appendOutput(piece, of: run)
        }
        #expect(file.count == AutomationRunStore.liveOutputBytes)
    }
}
