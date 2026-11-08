import DrakkarModel
import Foundation
import Testing

@Suite("Flow verdicts")
struct FlowVerdictTests {
    @Test("A check passes on status 0 and blocks with the status, output or time limit otherwise, naming the line only")
    func check() {
        #expect(FlowVerdict.check(title: "Tests", result: .finished(status: 0, output: "ok")) == .proceed)
        #expect(
            FlowVerdict.check(title: "Tests", result: .finished(status: 1, output: "1 failed"))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} failed (exit status 1).\n\n1 failed")
        )
        #expect(
            FlowVerdict.check(title: "Tests", result: .finished(status: 2, output: ""))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} failed (exit status 2).")
        )
        #expect(
            FlowVerdict.check(title: "Tests", result: .timedOut(after: .seconds(12)))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} timed out after 12 s.")
        )
        #expect(
            FlowVerdict.check(title: "Tests", result: .notStarted(reason: "cancelled"))
                == .block(reason: "Drakkar check \u{201C}Tests\u{201D} could not run: cancelled")
        )
    }

    @Test("A command on each message adds its output and how it ended, naming the line only")
    func messageOutput() {
        #expect(FlowVerdict.messageOutput(title: "Branch", result: .finished(status: 0, output: "")) == .proceed)
        #expect(
            FlowVerdict.messageOutput(title: "Branch", result: .finished(status: 0, output: "main"))
                == .context("Output of Drakkar flow line \u{201C}Branch\u{201D}:\nmain")
        )
        #expect(
            FlowVerdict.messageOutput(title: "Branch", result: .finished(status: 128, output: "not a repo"))
                == .context("Output of Drakkar flow line \u{201C}Branch\u{201D} (exit status 128):\nnot a repo")
        )
        #expect(
            FlowVerdict.messageOutput(title: "Branch", result: .timedOut(after: .seconds(5)))
                == .context("Drakkar flow line \u{201C}Branch\u{201D} timed out after 5 s.")
        )
        #expect(
            FlowVerdict.messageOutput(title: "Branch", result: .notStarted(reason: "cancelled"))
                == .context("Drakkar flow line \u{201C}Branch\u{201D} could not run: cancelled")
        )
    }

    @Test("The output tail keeps the last bytes and never starts inside a character")
    func tail() {
        let text = String(repeating: "a", count: 10) + "й" + "end"
        let tail = FlowCommandResult.tail(stdout: Data(text.utf8), stderr: Data(), limit: 4)
        #expect(tail == "end")
        #expect(FlowCommandResult.tail(stdout: Data("out".utf8), stderr: Data("err\n".utf8)) == "out\nerr")
        let big = Data(repeating: UInt8(ascii: "x"), count: 20_000)
        #expect(FlowCommandResult.tail(stdout: big, stderr: Data()).utf8.count == FlowCommandResult.outputLimit)
    }
}
