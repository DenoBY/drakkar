import DrakkarModel
import Testing

struct BranchNameTests {
    @Test("Names git check-ref-format --branch accepts")
    func valid() {
        for name in ["main", "feature/login-page", "ws-4", "fix/a.b", "v1@x", "release/2026.10"] {
            #expect(BranchName.isValid(name), "\(name)")
        }
    }

    @Test("Names git check-ref-format --branch rejects")
    func invalid() {
        let names = [
            "", "@", "HEAD", "-x", "/x", "x/", "a//b", "a..b", "x.", "x.lock", "a/x.lock/b", ".x", "a/.x", "a b",
            "a~b", "a^b", "a:b", "a?b", "a*b", "a[b", "a\\b", "a@{b", "a\u{7}b", "a\u{7F}b",
        ]
        for name in names {
            #expect(!BranchName.isValid(name), "\(name)")
        }
    }

    @Test("A name git rejects is refused before one that is taken; a free one is not refused")
    func refusal() {
        #expect(BranchName.refusal(of: "a b", existing: ["a b"]) == .invalid("a b"))
        #expect(BranchName.refusal(of: "feature/x", existing: ["feature/x"]) == .taken("feature/x"))
        #expect(BranchName.refusal(of: "feature/y", existing: ["feature/x"]) == nil)
    }

    @Test("A refusal reads the same under a form's field and as a sentence, which ends with a full stop")
    func refusalWords() {
        #expect(BranchNameRefusal.invalid("a b").phrase == "a b is not a usable branch name: no spaces, ~ ^ : ? * [ \\ or “..”")
        #expect(BranchNameRefusal.invalid("a b").sentence == "a b is not a usable branch name: no spaces, ~ ^ : ? * [ \\ or “..”.")
        #expect(BranchNameRefusal.taken("feature/x").sentence == "A branch named feature/x exists already.")
        #expect(BranchNameRefusal.taken("x", in: "web").phrase == "A branch named x exists already in web")
        #expect(ErrorText.of(WorktreeError.invalidBranch("a b")) == BranchNameRefusal.invalid("a b").sentence)
        #expect(ErrorText.of(WorktreeError.branchTaken("x")) == BranchNameRefusal.taken("x").sentence)
    }
}
