import Testing

@testable import DrakkarModel

@Suite("Shared database warning")
struct SharedDatabaseWarningTests {
    private let env = "APP_NAME=shop\nDB_DATABASE=shop\n"

    @Test("It shows with no setup, .env copied and a database key in it")
    func applies() {
        #expect(
            SharedDatabaseWarning.applies(hasSetup: false, copy: [".env*"], envFiles: [".env": env], dismissed: false)
        )
        #expect(
            SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envFiles: [".env": env], dismissed: false)
        )
    }

    @Test("Any other answer to the three conditions, or a dismissal, hides it")
    func hidden() {
        #expect(
            !SharedDatabaseWarning.applies(hasSetup: true, copy: [".env"], envFiles: [".env": env], dismissed: false)
        )
        #expect(
            !SharedDatabaseWarning.applies(
                hasSetup: false,
                copy: [".claude/*"],
                envFiles: [".env": env],
                dismissed: false
            )
        )
        #expect(!SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envFiles: [:], dismissed: false))
        #expect(
            !SharedDatabaseWarning.applies(
                hasSetup: false,
                copy: [".env"],
                envFiles: [".env": "APP=1\n"],
                dismissed: false
            )
        )
        #expect(
            !SharedDatabaseWarning.applies(hasSetup: false, copy: [".env"], envFiles: [".env": env], dismissed: true)
        )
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

    @Test("dotenv syntax: spaces around =, export with a tab, a BOM, quotes and inline comments")
    func syntax() {
        for line in [
            "DB_HOST = 127.0.0.1", "export\tDB_HOST=x", "\u{FEFF}DB_HOST=x", "DB_DATABASE=\"shop\"",
            "DB_DATABASE='shop'",
            "DATABASE_URL=postgres://x # main", "DB_CONNECTION=mysql",
        ] {
            #expect(SharedDatabaseWarning.namesDatabase("\(line)\r\n"), "\(line)")
        }
        for line in ["DB_HOST=", "DB_DATABASE=\"\"", "DB_HOST= # unset", "DB_CONNECTION=sqlite", "exportDB_HOST=x"] {
            #expect(!SharedDatabaseWarning.namesDatabase("\(line)\n"), "\(line)")
        }
    }

    @Test("Every copied .env file counts, templates do not")
    func envFiles() {
        let database = "DATABASE_URL=mysql://x/shop\n"
        #expect(
            SharedDatabaseWarning.applies(
                hasSetup: false,
                copy: [".env*"],
                envFiles: [".env": "APP=1\n", ".env.local": database],
                dismissed: false
            )
        )
        #expect(
            !SharedDatabaseWarning.applies(
                hasSetup: false,
                copy: [".env"],
                envFiles: [".env": "APP=1\n", ".env.local": database],
                dismissed: false
            )
        )
        for template in [".env.example", ".env.sample", ".env.dist", ".env.template", ".envrc", ".env."] {
            #expect(!SharedDatabaseWarning.isEnvFile(template), "\(template)")
            #expect(
                !SharedDatabaseWarning.applies(
                    hasSetup: false,
                    copy: [".env*"],
                    envFiles: [template: database],
                    dismissed: false
                ),
                "\(template)"
            )
        }
        #expect(SharedDatabaseWarning.isEnvFile(".env.local") && SharedDatabaseWarning.isEnvFile(".env.testing"))
    }

    @Test("Copy patterns match the root as gitignore does: **/, a leading / and folder-only patterns")
    func gitignorePatterns() {
        #expect(SharedDatabaseWarning.copies(".env", by: ["**/.env"]))
        #expect(SharedDatabaseWarning.copies(".env", by: ["/.env*"]))
        #expect(!SharedDatabaseWarning.copies(".env", by: [".env/"]))
        #expect(!SharedDatabaseWarning.copies(".env", by: [".env*", "!**/.env"]))
    }
}
