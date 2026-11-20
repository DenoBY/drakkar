import DrakkarModel
import Foundation
import Testing

struct FetchParserTests {
    @Test("One remote: git names none, so the lines are the only remote's, its first line without git's openings")
    func oneRemote() {
        let errors = "fatal: unable to access 'https://github.com/a/b.git/': Could not resolve host: github.com\n"
        let failures = GitParser.fetchFailures(errors, remotes: ["origin"])
        #expect(failures == [FetchFailure(remote: "origin", reason: "Could not resolve host: github.com")])
        #expect(failures.first?.line == "Couldn’t fetch origin: Could not resolve host: github.com")
    }

    @Test("Several remotes: each failed one ends with could not fetch, and the advice after the first line is left out")
    func severalRemotes() {
        let errors = """
            fatal: unable to access 'https://nope.invalid/x.git/': CONNECT tunnel failed, response 503
            error: could not fetch origin
            fatal: '/nonexistent/path' does not appear to be a git repository
            fatal: Could not read from remote repository.

            Please make sure you have the correct access rights
            and the repository exists.
            error: could not fetch up

            """
        let failures = GitParser.fetchFailures(errors, remotes: ["origin", "up", "fine"])
        #expect(
            failures.map(\.line) == [
                "Couldn’t fetch origin: CONNECT tunnel failed, response 503",
                "Couldn’t fetch up: '/nonexistent/path' does not appear to be a git repository",
            ]
        )
    }

    @Test("An ssh failure keeps ssh's own words; with no single remote to name, the line names none")
    func sshUnnamed() {
        let errors = """
            ssh: Could not resolve hostname github.com: nodename nor servname provided, or not known
            fatal: Could not read from remote repository.
            """
        let failures = GitParser.fetchFailures(errors, remotes: [])
        #expect(
            failures.map(\.line) == [
                "Couldn’t fetch: ssh: Could not resolve hostname github.com: nodename nor servname provided, or not known"
            ]
        )
        #expect(GitParser.fetchFailures("", remotes: ["origin"]).isEmpty)
    }
}
