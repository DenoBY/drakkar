import DrakkarModel
import Testing

struct LogRedactionTests {
    @Test func theHomeFolderIsTilde() {
        let detail = "fatal: not a git repository: /Users/deno/Projects/drakkar/.git"
        #expect(
            LogRedaction.redacted(detail, home: "/Users/deno")
                == "fatal: not a git repository: ~/Projects/drakkar/.git"
        )
        #expect(LogRedaction.redacted("/Users/deno/a", home: "/Users/deno/") == "~/a")
        #expect(LogRedaction.redacted("/Users/deno/a", home: "/") == "/Users/deno/a")
        #expect(LogRedaction.redacted("/Users/deno/a", home: nil) == "/Users/deno/a")
    }

    @Test func aLongDetailIsCutAtAWholeCharacter() {
        let long = String(repeating: "ж", count: 400)
        let cut = LogRedaction.redacted(long, home: nil)
        #expect(cut.utf8.count <= LogRedaction.detailLimit)
        #expect(cut.hasSuffix("…"))
        #expect(cut.dropLast().allSatisfy { $0 == "ж" })
        let short = String(repeating: "a", count: LogRedaction.detailLimit)
        #expect(LogRedaction.redacted(short, home: nil) == short)
    }

    @Test func secretsAfterTheirKeysAreMasked() {
        #expect(LogRedaction.redacted("url?token=abc123&x=1", home: nil) == "url?token=<redacted>&x=1")
        #expect(
            LogRedaction.redacted("X-Drakkar-Token: 0123abcd sent", home: nil) == "X-Drakkar-Token: <redacted> sent"
        )
        #expect(
            LogRedaction.redacted("Authorization: Bearer eyJhbGci.x", home: nil)
                == "Authorization: Bearer <redacted>"
        )
        #expect(LogRedaction.redacted(#"{"password": "hunter2"}"#, home: nil) == #"{"password": "<redacted>"}"#)
        #expect(LogRedaction.redacted("GITHUB_TOKEN=ghp_x y", home: nil) == "GITHUB_TOKEN=<redacted> y")
    }

    @Test func aQuotedValueIsMaskedToItsClosingQuote() {
        #expect(
            LogRedaction.redacted(#"{"password": "correct horse", "user": "me"}"#, home: nil)
                == #"{"password": "<redacted>", "user": "me"}"#
        )
        #expect(LogRedaction.redacted("token='a b c' rest", home: nil) == "token='<redacted>' rest")
        #expect(LogRedaction.redacted(#"{"secret": "a \" b"}"#, home: nil) == #"{"secret": "<redacted>"}"#)
        #expect(LogRedaction.redacted(#"password="never closed"#, home: nil) == #"password="<redacted>"#)
    }

    @Test func aKeyWithoutAValueOrInsideAWordStays() {
        #expect(LogRedaction.redacted("the token expired", home: nil) == "the token expired")
        #expect(LogRedaction.redacted("mytoken=abc", home: nil) == "mytoken=abc")
        #expect(LogRedaction.redacted("no password:", home: nil) == "no password:")
    }
}
