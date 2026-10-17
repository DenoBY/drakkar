import DrakkarCore
import Testing

struct GitOperationNameTests {
    private func ref(_ name: String, _ kind: Ref.Kind, _ target: String, upstream: String? = nil) -> BranchRef {
        let prefix =
            switch kind {
            case .local: "refs/heads/"
            case .remote: "refs/remotes/"
            default: "refs/tags/"
            }
        return BranchRef(name: name, fullName: prefix + name, kind: kind, target: target, upstream: upstream)
    }

    @Test("The upstream of the branch names the commit before a local branch at it")
    func upstreamFirst() {
        let refs = [
            ref("main", .local, "old", upstream: "origin/main"),
            ref("develop", .local, "abc123456"),
            ref("origin/main", .remote, "abc123456"),
        ]
        #expect(GitOperation.incomingName(of: "abc123456", branch: "main", refs: refs) == "origin/main")
    }

    @Test("Local branches come before remote branches and tags; the branch itself never names it")
    func localThenRemoteThenTag() {
        let refs = [
            ref("v1", .tag, "abc123456"),
            ref("origin/topic", .remote, "abc123456"),
            ref("topic", .local, "abc123456"),
            ref("main", .local, "abc123456"),
        ]
        #expect(GitOperation.incomingName(of: "abc123456", branch: "main", refs: refs) == "topic")
        #expect(
            GitOperation.incomingName(of: "abc123456", branch: "main", refs: Array(refs.prefix(2))) == "origin/topic"
        )
        #expect(GitOperation.incomingName(of: "abc123456", branch: "main", refs: Array(refs.prefix(1))) == "v1")
    }

    @Test("A commit no ref points at shows as a short hash")
    func shortHash() {
        #expect(GitOperation.incomingName(of: "abc123456789", branch: "main", refs: []) == "abc1234")
    }
}
