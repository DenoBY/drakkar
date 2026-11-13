import DrakkarCore
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("FetchScheduler")
struct FetchSchedulerTests {
    @Test("Interval comes from Settings; zero turns background fetch off")
    func interval() {
        var settings = Settings()
        #expect(FetchScheduler.interval(from: settings) == .seconds(600))
        settings.fetchIntervalMinutes = 0
        #expect(FetchScheduler.interval(from: settings) == nil)
    }

    @Test("Fetches every repository each round and reports failures")
    func rounds() async {
        let failing = URL(filePath: "/repos/failing", directoryHint: .isDirectory)
        let runner = FakeProcessRunner { request in
            request.currentDirectory == failing
                ? ProcessResult(status: 128, stderr: Data("fatal: unable to access remote\n".utf8))
                : ProcessResult(status: 0)
        }
        let scheduler = FetchScheduler(fetcher: RepositoryFetcher(git: CLIGitClient(runner: runner)))
        let repositories = [URL(filePath: "/repos/ok", directoryHint: .isDirectory), failing]

        var reports: [FetchScheduler.Report] = []
        for await report in scheduler.reports(every: .milliseconds(20), repositories: { repositories }) {
            reports.append(report)
            if reports.count == 4 { break }
        }
        #expect(reports.map(\.repository) == repositories + repositories)
        #expect(reports[0].error == nil)
        #expect(
            reports[1].error
                == .commandFailed(
                    command: "fetch",
                    status: 128,
                    message: "fatal: unable to access remote",
                    output: "fatal: unable to access remote\n"
                )
        )
        let fetches = runner.requests.filter { $0.arguments.contains("fetch") }
        #expect(fetches.allSatisfy { $0.timeout != nil })
        #expect(reports[0].outcome == .unchanged)
        #expect(reports[1].outcome == .updated)
    }
}
