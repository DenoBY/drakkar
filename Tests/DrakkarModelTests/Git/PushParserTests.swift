import DrakkarModel
import Testing

struct PushParserTests {
    private func rejection(_ line: String) -> PushRejection? {
        // Captured from `git push --porcelain` against a local bare remote.
        GitParser.pushRejection("To /remote.git\n\(line)\nDone\n", errors: "error: failed to push some refs\n")
    }

    @Test("Fetch first and non-fast-forward need an update")
    func needsUpdate() {
        #expect(rejection("!\tHEAD:refs/heads/main\t[rejected] (fetch first)") == .needsUpdate)
        #expect(rejection("!\trefs/heads/main:refs/heads/main\t[rejected] (non-fast-forward)") == .needsUpdate)
    }

    @Test("Stale lease, a fetched tip never taken in, and a remote hook refusal")
    func otherRejections() {
        #expect(rejection("!\tHEAD:refs/heads/main\t[rejected] (stale info)") == .staleLease)
        #expect(
            rejection("!\trefs/heads/main:refs/heads/main\t[rejected] (remote ref updated since checkout)")
                == .staleLease
        )
        #expect(
            rejection("!\tHEAD:refs/heads/main\t[remote rejected] (protected branch)")
                == .remote(reason: "protected branch", explanation: [])
        )
    }

    @Test("A refusal of GitHub's carries its own lines, without remote: and error:, its progress or empty lines")
    func gitHubRefusal() {
        // Captured from `git push --porcelain` to a protected branch on GitHub; stderr is not a terminal, so each
        // remote line ends in spaces.
        let output = """
            To github.com:octo/shop.git
            !\trefs/heads/main:refs/heads/main\t[remote rejected] (protected branch hook declined)
            Done

            """
        let errors =
            "remote: Resolving deltas:   0% (0/2)\rremote: Resolving deltas: 100% (2/2), completed with 2 local objects."
            + "        \n"
            + "remote: error: GH006: Protected branch update failed for refs/heads/main.        \n"
            + "remote: error: Changes must be made through a pull request.        \n"
            + "remote:         \n"
            + "error: failed to push some refs to 'github.com:octo/shop.git'\n"
        #expect(
            GitParser.pushRejection(output, errors: errors)
                == .remote(
                    reason: "protected branch hook declined",
                    explanation: [
                        "GH006: Protected branch update failed for refs/heads/main.",
                        "Changes must be made through a pull request.",
                    ]
                )
        )
        #expect(
            GitParser.pushRejection(output, errors: "error: failed to push some refs to 'github.com:octo/shop.git'\n")
                == .remote(reason: "protected branch hook declined", explanation: [])
        )
    }

    @Test("A pushed or up-to-date ref is no rejection")
    func accepted() {
        #expect(rejection(" \trefs/heads/main:refs/heads/main\t7c6604b..24f34e3") == nil)
        #expect(rejection("=\trefs/heads/main:refs/heads/main\t[up to date]") == nil)
    }
}
