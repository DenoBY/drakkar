import DrakkarCore
import Testing

struct FileTypeTests {
    @Test(
        "Whole file names win over extensions",
        arguments: [
            ("composer.json", FileType.json), ("composer.lock", .json), ("package.json", .npm),
            ("package-lock.json", .npm), ("pnpm-lock.yaml", .lock), ("Dockerfile", .docker),
            ("Dockerfile.prod", .docker), ("compose.yml", .docker), ("docker-compose.yaml", .docker),
            (".gitignore", .git), (".gitattributes", .git), ("README.md", .readme), ("readme", .readme),
            ("artisan", .blade), ("phpunit.xml", .phpunit), ("phpunit.xml.dist", .phpunit),
            (".env", .env), (".env.example", .env), (".env.local", .env),
        ]
    )
    func byName(name: String, type: FileType) {
        #expect(FileType.of(name) == type)
    }

    @Test(
        "The longest extension wins",
        arguments: [
            ("index.blade.php", FileType.blade), ("OrderController.php", .php), ("app.test.ts", .test),
            ("Button.spec.js", .test), ("app.ts", .typescript), ("App.tsx", .react), ("main.mjs", .javascript),
            ("app.scss", .sass), ("yarn.lock", .lock), ("Cargo.lock", .lock), ("logo.PNG", .image),
            ("icon.svg", .svg), ("notes.txt", .text), ("laravel.log", .log), ("schema.sql", .database),
            ("deploy.sh", .shell), ("Package.swift", .swift), ("CHANGELOG.md", .markdown),
            ("orders.csv", .table), ("stock.TSV", .table), ("budget.xlsx", .table), ("macros.XLSM", .table),
            ("report.xltx", .table), ("demo.mp4", .video), ("clip.MOV", .video), ("talk.m4v", .video),
            ("intro.webm", .video), ("movie.mkv", .video), ("old.avi", .video),
        ]
    )
    func byExtension(name: String, type: FileType) {
        #expect(FileType.of(name) == type)
    }

    @Test("Paths count by their last component")
    func path() {
        #expect(FileType.of("resources/views/index.blade.php") == .blade)
        #expect(FileType.of("docs/README.md") == .readme)
        #expect(FileType.of("readme.d/notes.php") == .php)
    }

    @Test(
        "Unknown files and dotfiles without a mapped name have no type",
        arguments: ["model.stub", "Makefile", ".zshrc", "LICENSE", "archive.", ""]
    )
    func unknown(name: String) {
        #expect(FileType.of(name) == nil)
    }
}
