import DrakkarCore
import Testing

struct BranchNameTests {
    @Test("Compose type and slug, or slug alone")
    func compose() {
        #expect(BranchName.compose(type: "feature", name: "Login page") == "feature/login-page")
        #expect(BranchName.compose(type: nil, name: "Login page") == "login-page")
        #expect(BranchName.compose(type: " ", name: "ws-4") == "ws-4")
        #expect(BranchName.compose(type: "fix", name: "!!!") == "")
    }

    @Test("Slug: lowercase ASCII words joined by dashes, transliterated")
    func slug() {
        #expect(BranchName.slug(from: "  Fix the crash: on save!! ") == "fix-the-crash-on-save")
        #expect(BranchName.slug(from: "Café déjà vu") == "cafe-deja-vu")
        #expect(BranchName.slug(from: "Починить вход") == "pocinit-vhod")
        #expect(BranchName.slug(from: "") == "")
    }

    @Test("A long slug is cut at a word boundary")
    func longSlug() {
        let slug = BranchName.slug(from: String(repeating: "word ", count: 30))
        #expect(slug.count <= BranchName.maxSlugLength)
        #expect(!slug.hasSuffix("-"))
        #expect(slug.hasSuffix("word"))
        #expect(BranchName.slug(from: String(repeating: "x", count: 80)).count == BranchName.maxSlugLength)
    }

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

    @Test("Composed names from titles are valid branches")
    func composedAreValid() {
        #expect(BranchName.isValid(BranchName.compose(type: "feature", name: "..weird ~ title.lock")))
    }
}
