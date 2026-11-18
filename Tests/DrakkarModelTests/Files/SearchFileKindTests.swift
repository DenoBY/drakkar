import DrakkarModel
import Testing

struct SearchFileKindTests {
    @Test(
        "Code is source, by its extension",
        arguments: [
            "app/Http/Controllers/UserController.php", "Sources/DrakkarUI/Files/HitPreview.swift", "src/index.ts",
            "src/App.tsx", "web/main.js", "tools/run.py", "cmd/main.go", "lib/user.rb", "Main.java", "Main.kt",
            "src/lib.rs", "src/x.c", "src/x.cpp", "include/x.h", "Scripts/check.sh",
        ]
    )
    func source(path: String) {
        #expect(SearchFileKind.of(path) == .source)
    }

    @Test(
        "Tests go by their folder or their name",
        arguments: [
            "tests/Feature/UserTest.php", "test/user.js", "spec/models/user_spec.rb", "web/__tests__/a.js",
            "Tests/DrakkarModelTests/Files/SearchFileKindTests.swift", "app/UserTest.php", "pkg/user_test.go",
            "tools/test_user.py", "src/user.spec.ts", "src/user.test.js", "tests/fixtures/data.json",
        ]
    )
    func test(path: String) {
        #expect(SearchFileKind.of(path) == .test)
    }

    @Test("A name that only ends in “test” letters is not a test")
    func notTest() {
        #expect(SearchFileKind.of("app/Latest.php") == .source)
        #expect(SearchFileKind.of("app/contest.php") == .source)
        #expect(SearchFileKind.of("app/Testing/Tools.php") == .source)
    }

    @Test(
        "Templates and styles, a Blade view before plain PHP",
        arguments: [
            "resources/views/welcome.blade.php", "templates/base.twig", "app/views/index.erb", "public/index.html",
            "src/App.vue", "src/Card.svelte", "resources/css/app.css", "resources/sass/app.scss", "a.less",
        ]
    )
    func template(path: String) {
        #expect(SearchFileKind.of(path) == .template)
    }

    @Test(
        "Configuration, documentation and anything without code",
        arguments: [
            "composer.json", "config/app.yaml", ".github/workflows/ci.yml", "Cargo.toml", "php.ini", "phpunit.xml",
            ".env.example", ".env", "README.md", "docs/notes.txt", "Makefile", "artisan",
        ]
    )
    func configuration(path: String) {
        #expect(SearchFileKind.of(path) == .configuration)
    }

    @Test(
        "Generated and service files: locks, minified, maps, logs, build output, snapshots",
        arguments: [
            "composer.lock", "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.lock", "Gemfile.lock",
            "Package.resolved", "web/package-lock.json", "public/js/app.min.js", "public/css/app.min.css",
            "public/js/app.js.map", "storage/logs/laravel.log", "debug.log", "dist/app.js", "build/main.js",
            "coverage/index.html", "web/.next/server/page.js", "src/__snapshots__/a.snap", "src/a.test.js.snap",
            "storage/framework/views/abc.php", "storage/framework/cache/data/x", "bootstrap/cache/services.php",
            "public/build/assets/app.js",
        ]
    )
    func generated(path: String) {
        #expect(SearchFileKind.of(path) == .generated)
    }

    @Test("Build folders below the root are sources, as NoisePaths has them; vendor is not generated")
    func nestedBuild() {
        #expect(SearchFileKind.of("src/build/Builder.swift") == .source)
        #expect(SearchFileKind.of("vendor/laravel/framework/src/Foundation/Application.php") == .source)
    }

    @Test("The kinds come in order: source, tests, templates, configuration, generated")
    func order() {
        #expect(SearchFileKind.allCases.sorted() == [.source, .test, .template, .configuration, .generated])
    }

    @Test("Find in files leaves out locks, minified files, maps, logs and Laravel's caches by default")
    func excluded() {
        for path in [
            "composer.lock", "web/yarn.lock", "public/js/app.min.js", "a.min.css", "app.js.map", "storage/logs/a.log",
            "logs/app.log", "storage/framework/views/x.php", "storage/framework/cache/data/x", "bootstrap/cache/p.php",
            "public/build/assets/app.js",
        ] {
            #expect(SearchFileTable.isExcluded(path), "\(path)")
        }
        for path in ["app/Models/User.php", "storage/app/public/a.txt", "composer.json", "lockfile.md", "sitemap.xml"] {
            #expect(!SearchFileTable.isExcluded(path), "\(path)")
        }
        #expect(SearchFileTable.isGeneratedFolder("storage/logs"))
        #expect(SearchFileTable.isGeneratedFolder("storage/framework/views/abc"))
        #expect(!SearchFileTable.isGeneratedFolder("storage"))
    }

    @Test("The distance between two files is the folders up from one and down to the other")
    func distance() {
        #expect(SearchDistance.between("app/Actions/A.php", "app/Actions/B.php") == 0)
        #expect(SearchDistance.between("app/Actions/A.php", "app/Models/User.php") == 2)
        #expect(SearchDistance.between("app/Actions/A.php", "app/Models/Sub/User.php") == 3)
        #expect(SearchDistance.between("README.md", "app/Models/User.php") == 2)
        #expect(SearchDistance.between("app/Actions/A.php", "composer.json") == 2)
    }
}
