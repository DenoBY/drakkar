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
}
