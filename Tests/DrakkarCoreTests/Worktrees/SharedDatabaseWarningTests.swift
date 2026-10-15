import Testing

@testable import DrakkarCore

@Suite("Shared database warning")
struct SharedDatabaseWarningTests {
    private let env = "APP_NAME=shop\nDB_DATABASE=shop\n"

    @Test("It shows with no setup, .env copied and a database key in it")
    func applies() {
        #expect(SharedDatabaseWarning.applies(hasSetup: false, copy: [".env*"], envText: env, dismissed: false))
        #expect(SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envText: env, dismissed: false))
    }

    @Test("Any other answer to the three conditions, or a dismissal, hides it")
    func hidden() {
        #expect(!SharedDatabaseWarning.applies(hasSetup: true, copy: [".env"], envText: env, dismissed: false))
        #expect(!SharedDatabaseWarning.applies(hasSetup: false, copy: [".claude/*"], envText: env, dismissed: false))
        #expect(!SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envText: nil, dismissed: false))
        #expect(!SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envText: "APP=1\n", dismissed: false))
        #expect(!SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envText: env, dismissed: true))
    }

    @Test("A later negation removes .env from the copy list")
    func negation() {
        #expect(!SharedDatabaseWarning.copies(".env", by: [".env*", "!.env"]))
        #expect(SharedDatabaseWarning.copies(".env", by: ["!.env", ".env*"]))
    }

    @Test("Every database key counts; comments and other keys do not")
    func keys() {
        for key in [
            "DB_DATABASE=a", "DB_HOST=x", "DATABASE_URL=postgres://x", "DB_CONNECTION=mysql", "POSTGRES_DB=a",
            "MYSQL_DATABASE=a", "MONGO_URL=m", "MONGODB_URI=m", "export DB_HOST=x", "  DB_HOST=x",
        ] {
            #expect(SharedDatabaseWarning.namesDatabase("A=1\n\(key)\n"), "\(key)")
        }
        #expect(!SharedDatabaseWarning.namesDatabase("# DB_HOST=x\nDB_HOSTNAME=x\nAPP_DB_HOST=x\n"))
    }
}
