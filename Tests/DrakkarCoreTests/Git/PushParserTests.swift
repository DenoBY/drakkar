import DrakkarCore
import Testing

struct PushParserTests {
    private func rejection(_ line: String) -> PushRejection? {
        // Captured from `git push --porcelain` against a local bare remote.
        GitParser.pushRejection("To /remote.git\n\(line)\nDone\n")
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
                == .remote(reason: "protected branch")
        )
    }

    @Test("A pushed or up-to-date ref is no rejection")
    func accepted() {
        #expect(rejection(" \trefs/heads/main:refs/heads/main\t7c6604b..24f34e3") == nil)
        #expect(rejection("=\trefs/heads/main:refs/heads/main\t[up to date]") == nil)
    }
}
