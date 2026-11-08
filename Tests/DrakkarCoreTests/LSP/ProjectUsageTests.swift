import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct ProjectUsageTests {
    /// A declaration as a test expects it: the name, and what the editor does with it.
    private struct Expected: Equatable, CustomStringConvertible {
        var name: String
        var verdict: MemberDeclaration.Verdict
        var mayOverride = false

        var description: String { "\(name) \(verdict)\(mayOverride ? " may override" : "")" }
    }

    /// The server's symbol named `name`, at its `occurrence`-th word in `text`.
    private func symbol(
        _ name: String,
        _ kind: SymbolKind,
        in text: String,
        occurrence: Int = 0,
        children: [DocumentSymbol] = []
    ) -> DocumentSymbol {
        // The server's name may carry a receiver or parentheses the code does not: `(*Job).Run`, `run()`.
        var word = name.hasPrefix("(") ? String(name.split(separator: ".").last ?? "") : name
        if let paren = word.firstIndex(of: "(") { word = String(word[..<paren]) }
        var found: [LSPPosition] = []
        for (row, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var search = line.startIndex..<line.endIndex
            while let range = line.range(of: word, range: search) {
                found.append(
                    LSPPosition(line: row, character: line.utf16.distance(from: line.startIndex, to: range.lowerBound))
                )
                search = range.upperBound..<line.endIndex
            }
        }
        let start = found[occurrence]
        let end = LSPPosition(line: start.line, character: start.character + word.utf16.count)
        let range = LSPRange(start: start, end: end)
        return DocumentSymbol(name: name, kind: kind, range: range, selectionRange: range, children: children)
    }

    private func check(
        _ text: String,
        _ file: String,
        _ symbols: (String) -> [DocumentSymbol],
        expect: [Expected]
    ) throws {
        let language = try #require(SyntaxLanguage.forPath(file))
        let found = ProjectUsage.declarations(
            in: symbols(text),
            text: text,
            language: language,
            encoding: .utf16,
            fileName: file
        )
        #expect(found.map { Expected(name: $0.name, verdict: $0.verdict, mayOverride: $0.mayOverride) } == expect)
    }

    @Test(
        "PHP: public constants and methods are asked about; a private one, the constructor and a member with an attribute are not"
    )
    func php() throws {
        let text = """
            <?php
            namespace App;

            class JobUtils
            {
                public const LOCK_INFINITE = -1;
                public const LOCK_NOWAIT = 0;
                private const SECRET = 1;
                protected int $timeout = 0;

                public function __construct(private int $limit) {}

                /** @deprecated Use lockInfo() */
                public function oldLock(): void {}

                #[Route('/jobs/lock')]
                public function lockInfo(): int
                {
                    return self::LOCK_INFINITE;
                }

                public function __toString(): string { return ''; }
            }
            """
        try check(
            text,
            "a.php",
            { text in
                [
                    symbol(
                        "App",
                        .namespace,
                        in: text,
                        children: [
                            symbol(
                                "JobUtils",
                                .class,
                                in: text,
                                children: [
                                    symbol("LOCK_INFINITE", .constant, in: text),
                                    symbol("LOCK_NOWAIT", .constant, in: text),
                                    symbol("SECRET", .constant, in: text),
                                    symbol("$timeout", .property, in: text),
                                    symbol("$limit", .property, in: text),
                                    symbol("__construct", .constructor, in: text),
                                    symbol("oldLock", .method, in: text),
                                    symbol("lockInfo", .method, in: text, occurrence: 1),
                                    symbol("__toString", .method, in: text),
                                ]
                            )
                        ]
                    )
                ]
            },
            expect: [
                Expected(name: "LOCK_INFINITE", verdict: .check),
                Expected(name: "LOCK_NOWAIT", verdict: .check),
                Expected(name: "$timeout", verdict: .check),
                Expected(name: "__construct", verdict: .excluded(.constructor)),
                Expected(name: "oldLock", verdict: .check),
                Expected(name: "lockInfo", verdict: .excluded(.annotated)),
                Expected(name: "__toString", verdict: .excluded(.specialName)),
            ]
        )
    }

    @Test("PHP: a member of a class with a parent may override, one of an interface or abstract is a contract")
    func phpSupertypes() throws {
        let text = """
            <?php
            interface Locker
            {
                public function lock(): void;
            }

            abstract class Job extends Base implements Locker
            {
                abstract protected function work(): void;

                public function lock(): void {}
            }
            """
        try check(
            text,
            "a.php",
            { text in
                [
                    symbol("Locker", .interface, in: text, children: [symbol("lock", .method, in: text)]),
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("work", .method, in: text),
                            symbol("lock", .method, in: text, occurrence: 1),
                        ]
                    ),
                ]
            },
            expect: [
                Expected(name: "lock", verdict: .excluded(.contract)),
                Expected(name: "work", verdict: .excluded(.contract), mayOverride: true),
                Expected(name: "lock", verdict: .check, mayOverride: true),
            ]
        )
    }

    @Test(
        "Python: every member of a class and every function of the module; a decorated one, a dunder and a nested function are not"
    )
    func python() throws {
        let text = """
            import functools


            class Job(Base):
                LOCK_NOWAIT = 0

                def __init__(self):
                    self.timeout = 1

                @functools.cache
                def decorated(self):
                    return 1

                def run(self):
                    return 2


            def module_function():
                def inner():
                    pass
            """
        try check(
            text,
            "a.py",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("LOCK_NOWAIT", .constant, in: text),
                            symbol("__init__", .method, in: text),
                            symbol("decorated", .method, in: text),
                            symbol("run", .method, in: text),
                            symbol("timeout", .variable, in: text),
                        ]
                    ),
                    symbol("module_function", .function, in: text, children: [symbol("inner", .function, in: text)]),
                ]
            },
            expect: [
                Expected(name: "LOCK_NOWAIT", verdict: .check, mayOverride: true),
                Expected(name: "__init__", verdict: .excluded(.specialName), mayOverride: true),
                Expected(name: "timeout", verdict: .check, mayOverride: true),
                Expected(name: "decorated", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "run", verdict: .check, mayOverride: true),
                Expected(name: "module_function", verdict: .check),
            ]
        )
    }

    @Test("Go: in a _test.go file the runner's Test, Benchmark, Example and Fuzz functions are not asked about")
    func goTests() throws {
        let text = """
            package jobs

            func TestMain(m *testing.M) {}
            func TestRun(t *testing.T) {}
            func BenchmarkRun(b *testing.B) {}
            func ExampleRun() {}
            func FuzzRun(f *testing.F) {}
            func Helper() {}
            """
        let names = ["TestMain", "TestRun", "BenchmarkRun", "ExampleRun", "FuzzRun", "Helper"]
        let symbols = { (text: String) in names.map { self.symbol($0, .function, in: text) } }
        try check(
            text,
            "jobs_test.go",
            symbols,
            expect: names.dropLast().map { Expected(name: $0, verdict: .excluded(.test)) }
                + [Expected(name: "Helper", verdict: .check)]
        )
        try check(text, "jobs.go", symbols, expect: names.map { Expected(name: $0, verdict: .check) })
    }

    @Test(
        "Python: in a test file test functions and the members of a Test class are not asked about; in conftest.py nothing is",
        arguments: ["test_jobs.py", "jobs_test.py", "conftest.py", "jobs.py"]
    )
    func pythonTests(file: String) throws {
        let text = """
            def test_run():
                pass


            def helper():
                pass


            class TestJob:
                def setup_method(self):
                    pass

                def test_stop(self):
                    pass


            class Fixture:
                def test_like(self):
                    pass

                def build(self):
                    pass
            """
        let test = MemberDeclaration.Verdict.excluded(.test)
        let verdicts: [MemberDeclaration.Verdict] =
            switch file {
            case "conftest.py": Array(repeating: test, count: 6)
            case "jobs.py": Array(repeating: .check, count: 6)
            default: [test, .check, test, test, test, .check]
            }
        try check(
            text,
            file,
            { text in
                [
                    symbol("test_run", .function, in: text),
                    symbol("helper", .function, in: text),
                    symbol(
                        "TestJob",
                        .class,
                        in: text,
                        children: [
                            symbol("setup_method", .method, in: text),
                            symbol("test_stop", .method, in: text),
                        ]
                    ),
                    symbol(
                        "Fixture",
                        .class,
                        in: text,
                        children: [
                            symbol("test_like", .method, in: text),
                            symbol("build", .method, in: text),
                        ]
                    ),
                ]
            },
            expect: zip(["test_run", "helper", "setup_method", "test_stop", "test_like", "build"], verdicts).map {
                Expected(name: $0, verdict: $1)
            }
        )
    }

    @Test(
        "TypeScript: private and #private members are left out; override, decorator, constructor and interface members are not asked about"
    )
    func typescript() throws {
        let text = """
            class Job extends Base implements Runner {
              static readonly LIMIT = 1;
              private secret = 2;
              #hidden = 3;
              @Input() label = "";
              override run(): void {}
              constructor() { super(); }
              stop(): void {}
            }

            interface Runner {
              run(): void;
            }
            """
        try check(
            text,
            "a.ts",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("LIMIT", .property, in: text),
                            symbol("secret", .property, in: text),
                            symbol("#hidden", .property, in: text),
                            symbol("label", .property, in: text),
                            symbol("run", .method, in: text),
                            symbol("constructor", .constructor, in: text),
                            symbol("stop", .method, in: text),
                        ]
                    ),
                    symbol(
                        "Runner",
                        .interface,
                        in: text,
                        occurrence: 1,
                        children: [symbol("run", .method, in: text, occurrence: 1)]
                    ),
                ]
            },
            expect: [
                Expected(name: "LIMIT", verdict: .check, mayOverride: true),
                Expected(name: "label", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "run", verdict: .excluded(.overrides), mayOverride: true),
                Expected(name: "constructor", verdict: .excluded(.constructor), mayOverride: true),
                Expected(name: "stop", verdict: .check, mayOverride: true),
                Expected(name: "run", verdict: .excluded(.contract)),
            ]
        )
    }

    @Test("Go: exported names only; a method may meet an interface without naming it")
    func go() throws {
        let text = """
            package jobs

            const Limit = 1
            const hidden = 2

            type Job struct {
            \tName   string
            \tsecret int
            }

            func (j *Job) Run() {}
            func (j *Job) stop() {}
            func New() *Job { return nil }

            type Runner interface {
            \tRun()
            }
            """
        try check(
            text,
            "a.go",
            { text in
                [
                    symbol("Limit", .constant, in: text),
                    symbol("hidden", .constant, in: text),
                    symbol(
                        "Job",
                        .struct,
                        in: text,
                        children: [
                            symbol("Name", .field, in: text),
                            symbol("secret", .field, in: text),
                        ]
                    ),
                    symbol("(*Job).Run", .method, in: text),
                    symbol("(*Job).stop", .method, in: text),
                    symbol("New", .function, in: text),
                    // The second `Run` is in `Runner`.
                    symbol("Runner", .interface, in: text, children: [symbol("Run", .method, in: text, occurrence: 2)]),
                ]
            },
            expect: [
                Expected(name: "Limit", verdict: .check),
                Expected(name: "Name", verdict: .check),
                Expected(name: "Run", verdict: .check, mayOverride: true),
                Expected(name: "New", verdict: .check),
                Expected(name: "Run", verdict: .excluded(.contract), mayOverride: true),
            ]
        )
    }

    @Test("Rust: pub members only; an attribute before the item excludes it")
    func rust() throws {
        let text = """
            pub struct Job { pub name: String, secret: i32 }

            impl Job {
                pub const LIMIT: i32 = 1;
                #[inline]
                pub fn fast(&self) {}
                pub fn run(&self) {}
                fn hidden(&self) {}
            }
            """
        try check(
            text,
            "a.rs",
            { text in
                [
                    symbol(
                        "Job",
                        .struct,
                        in: text,
                        children: [
                            symbol("name", .field, in: text),
                            symbol("secret", .field, in: text),
                        ]
                    ),
                    symbol(
                        "impl Job",
                        .object,
                        in: text,
                        children: [
                            symbol("LIMIT", .constant, in: text),
                            symbol("fast", .method, in: text),
                            symbol("run", .method, in: text),
                            symbol("hidden", .method, in: text),
                        ]
                    ),
                ]
            },
            expect: [
                Expected(name: "name", verdict: .check),
                Expected(name: "LIMIT", verdict: .check),
                Expected(name: "fast", verdict: .excluded(.annotated)),
                Expected(name: "run", verdict: .check),
            ]
        )
    }

    @Test("Java: package-private counts as visible; an annotation and a constructor are not asked about")
    func java() throws {
        let text = """
            public class Job extends Base {
                public static final int LIMIT = 1;
                private int secret;
                @Override
                public void run() {}
                public Job() {}
                void stop() {}
            }
            """
        try check(
            text,
            "A.java",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("LIMIT", .constant, in: text),
                            symbol("secret", .field, in: text),
                            symbol("run", .method, in: text),
                            symbol("Job", .constructor, in: text, occurrence: 1),
                            symbol("stop", .method, in: text),
                        ]
                    )
                ]
            },
            expect: [
                Expected(name: "LIMIT", verdict: .check, mayOverride: true),
                Expected(name: "run", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "Job", verdict: .excluded(.constructor), mayOverride: true),
                Expected(name: "stop", verdict: .check, mayOverride: true),
            ]
        )
    }

    @Test("Kotlin: public by default; override, an annotation and a private member are not asked about")
    func kotlin() throws {
        let text = """
            class Job : Base(), Runner {
              val limit = 1
              private val secret = 2
              override fun run() {}
              @Test fun check() {}
              fun stop() {}
            }
            """
        try check(
            text,
            "a.kt",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("limit", .property, in: text),
                            symbol("secret", .property, in: text),
                            symbol("run", .method, in: text),
                            symbol("check", .method, in: text),
                            symbol("stop", .method, in: text),
                        ]
                    )
                ]
            },
            expect: [
                Expected(name: "limit", verdict: .check, mayOverride: true),
                Expected(name: "run", verdict: .excluded(.overrides), mayOverride: true),
                Expected(name: "check", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "stop", verdict: .check, mayOverride: true),
            ]
        )
    }

    @Test("C#: private by default; a destructor, an attribute and override are not asked about")
    func csharp() throws {
        let text = """
            public class Job : Base, IRunner {
              public const int Limit = 1;
              int secret;
              [Test] public void Check() {}
              public override void Run() {}
              ~Job() {}
              public int Size { get; set; }
            }
            """
        try check(
            text,
            "a.cs",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("Limit", .constant, in: text),
                            symbol("secret", .field, in: text),
                            symbol("Check", .method, in: text),
                            // The first `Run` is in `IRunner`.
                            symbol("Run", .method, in: text, occurrence: 1),
                            symbol("Job", .method, in: text, occurrence: 1),
                            symbol("Size", .property, in: text),
                        ]
                    )
                ]
            },
            expect: [
                Expected(name: "Limit", verdict: .check, mayOverride: true),
                Expected(name: "Check", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "Run", verdict: .excluded(.overrides), mayOverride: true),
                Expected(name: "Size", verdict: .check, mayOverride: true),
            ]
        )
    }

    @Test("Swift: internal counts as visible; init, an attribute and override are not asked about")
    func swift() throws {
        let text = """
            public class Job: Base, Runner {
              public static let limit = 1
              private var secret = 1
              @objc public func check() {}
              public override func run() {}
              public init() {}
              func stop() {}
            }
            """
        try check(
            text,
            "a.swift",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("limit", .property, in: text),
                            symbol("secret", .property, in: text),
                            symbol("check()", .method, in: text),
                            symbol("run()", .method, in: text),
                            symbol("init()", .constructor, in: text),
                            symbol("stop()", .method, in: text),
                        ]
                    )
                ]
            },
            expect: [
                Expected(name: "limit", verdict: .check, mayOverride: true),
                Expected(name: "check", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "run", verdict: .excluded(.overrides), mayOverride: true),
                Expected(name: "init", verdict: .excluded(.constructor), mayOverride: true),
                Expected(name: "stop", verdict: .check, mayOverride: true),
            ]
        )
    }

    @Test(
        "C++: public and protected sections, struct members, free functions and global constants; private, static and anonymous ones are left out"
    )
    func cpp() throws {
        let text = """
            namespace { int hidden() { return 1; } }
            static int local() { return 2; }
            const int kLimit = 10;
            int counter = 0;
            int usedFree() { return 0; }
            int main() { return 0; }
            void Job::stop() {}
            class Job : public Base {
                int implicitPrivate;
            public:
                Job();
                ~Job();
                void run() override;
                static const int kMax = 3;
                virtual void hook() {}
                [[nodiscard]] int size();
                bool operator==(const Job &other) const;
            protected:
                int guarded;
            private:
                void helper();
            };
            struct Point { int px; private: int py; };
            """
        try check(
            text,
            "a.cpp",
            { text in
                [
                    symbol("namespace", .namespace, in: text, children: [symbol("hidden", .function, in: text)]),
                    symbol("local", .function, in: text),
                    symbol("kLimit", .variable, in: text),
                    symbol("counter", .variable, in: text),
                    symbol("usedFree", .function, in: text),
                    symbol("main", .function, in: text),
                    symbol("stop", .method, in: text),
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        occurrence: 1,
                        children: [
                            symbol("implicitPrivate", .field, in: text),
                            symbol("Job", .constructor, in: text, occurrence: 2),
                            symbol("~Job", .constructor, in: text),
                            symbol("run", .method, in: text),
                            symbol("kMax", .property, in: text),
                            symbol("hook", .method, in: text),
                            symbol("size", .method, in: text),
                            symbol("operator==", .method, in: text),
                            symbol("guarded", .field, in: text),
                            symbol("helper", .method, in: text),
                        ]
                    ),
                    symbol(
                        "Point",
                        .struct,
                        in: text,
                        children: [
                            symbol("px", .field, in: text),
                            symbol("py", .field, in: text),
                        ]
                    ),
                ]
            },
            expect: [
                Expected(name: "kLimit", verdict: .check),
                Expected(name: "usedFree", verdict: .check),
                Expected(name: "main", verdict: .excluded(.specialName)),
                Expected(name: "Job", verdict: .excluded(.constructor), mayOverride: true),
                Expected(name: "~Job", verdict: .excluded(.constructor), mayOverride: true),
                Expected(name: "run", verdict: .excluded(.overrides), mayOverride: true),
                Expected(name: "kMax", verdict: .check, mayOverride: true),
                Expected(name: "hook", verdict: .excluded(.contract), mayOverride: true),
                Expected(name: "size", verdict: .excluded(.annotated), mayOverride: true),
                Expected(name: "operator==", verdict: .excluded(.specialName), mayOverride: true),
                Expected(name: "guarded", verdict: .check, mayOverride: true),
                Expected(name: "px", verdict: .check),
            ]
        )
    }

    @Test("C: functions and global variables; static ones and a struct's fields are left out, main is the runtime's")
    func c() throws {
        let text = """
            static int file_local(void) { return 1; }
            int counter = 0;
            const int limit = 2;
            static int hidden_global = 2;
            int used_func(void) { return counter; }
            int *ptr_func(void);
            int main(void) { return 0; }
            struct point { int px; };
            """
        let symbols = [
            symbol("file_local", .function, in: text),
            symbol("counter", .variable, in: text),
            symbol("limit", .variable, in: text),
            symbol("hidden_global", .variable, in: text),
            symbol("used_func", .function, in: text),
            symbol("ptr_func", .function, in: text),
            symbol("main", .function, in: text),
            symbol("point", .struct, in: text, children: [symbol("px", .field, in: text)]),
        ]
        let language = try #require(SyntaxLanguage.forPath("a.c"))
        let found = ProjectUsage.declarations(in: symbols, text: text, language: language, encoding: .utf16)
        #expect(found.map(\.name) == ["counter", "limit", "used_func", "ptr_func", "main"])
        #expect(found.map(\.kind) == [.variable, .constant, .function, .function, .function])
        #expect(found.map(\.verdict) == [.check, .check, .check, .check, .excluded(.specialName)])
        #expect(found.first?.unusedMessage == "Variable 'counter' is never used in the project")
    }

    @Test(
        "Ruby: methods before private or protected and constants; private :x, private def and initialize are not asked about"
    )
    func ruby() throws {
        let text = """
            class Job < Base
              LIMIT = 1
              HIDDEN = 2
              private_constant :HIDDEN
              def initialize; end
              def run; end
              def self.build; end
              def ==(other); end
              protected
              def shielded; end
              private
              def helper; end
              public
              def again; end
              private def inline_private; end
              def later; end
              private :later
            end
            module Util
              VERSION = "1"
              def self.go; end
            end
            """
        try check(
            text,
            "a.rb",
            { text in
                [
                    symbol(
                        "Job",
                        .class,
                        in: text,
                        children: [
                            symbol("LIMIT", .constant, in: text),
                            symbol("HIDDEN", .constant, in: text),
                            symbol("initialize", .method, in: text),
                            symbol("run", .method, in: text),
                            symbol("build", .method, in: text),
                            symbol("==", .method, in: text),
                            symbol("shielded", .method, in: text),
                            symbol("helper", .method, in: text),
                            symbol("again", .method, in: text),
                            symbol("inline_private", .method, in: text),
                            symbol("later", .method, in: text),
                        ]
                    ),
                    symbol(
                        "Util",
                        .module,
                        in: text,
                        children: [
                            symbol("VERSION", .constant, in: text),
                            symbol("go", .method, in: text),
                        ]
                    ),
                ]
            },
            expect: [
                Expected(name: "LIMIT", verdict: .check, mayOverride: true),
                Expected(name: "initialize", verdict: .excluded(.constructor), mayOverride: true),
                Expected(name: "run", verdict: .check, mayOverride: true),
                Expected(name: "build", verdict: .check, mayOverride: true),
                Expected(name: "==", verdict: .excluded(.specialName), mayOverride: true),
                Expected(name: "again", verdict: .check, mayOverride: true),
                Expected(name: "VERSION", verdict: .check),
                Expected(name: "go", verdict: .check),
            ]
        )
    }

    @Test(
        "Lua: global functions and the fields of tables; local ones, global variables and metamethods are not asked about"
    )
    func lua() throws {
        let text = """
            local M = {}
            M.limit = 1
            function M.run() end
            function M:method() end
            local function helper() end
            function global_fn() end
            local hidden = 1
            gvar = 2
            M.__index = M
            return M
            """
        try check(
            text,
            "a.lua",
            { text in
                [
                    symbol("M", .variable, in: text),
                    symbol("limit", .field, in: text),
                    symbol("M.run", .function, in: text),
                    symbol("M:method", .method, in: text),
                    symbol("helper", .function, in: text),
                    symbol("global_fn", .function, in: text),
                    symbol("hidden", .variable, in: text),
                    symbol("gvar", .variable, in: text),
                    symbol("__index", .field, in: text),
                ]
            },
            expect: [
                Expected(name: "limit", verdict: .check),
                Expected(name: "M.run", verdict: .check),
                Expected(name: "M:method", verdict: .check),
                Expected(name: "global_fn", verdict: .check),
                Expected(name: "__index", verdict: .excluded(.specialName)),
            ]
        )
    }

    @Test("A name the file's code writes again is noted; a comment or a string does not count")
    func namedElsewhere() throws {
        let text = """
            <?php
            class Job
            {
                public const USED = 1;
                public const MENTIONED = 2;

                /** MENTIONED in a comment */
                public function run(): string
                {
                    return self::USED . 'MENTIONED';
                }
            }
            """
        let symbols = [
            symbol(
                "Job",
                .class,
                in: text,
                children: [
                    symbol("USED", .constant, in: text),
                    symbol("MENTIONED", .constant, in: text),
                ]
            )
        ]
        let language = try #require(SyntaxLanguage.forPath("a.php"))
        let found = ProjectUsage.declarations(in: symbols, text: text, language: language, encoding: .utf16)
        #expect(found.map(\.name) == ["USED", "MENTIONED"])
        #expect(found.map(\.isNamedElsewhere) == [true, false])
    }

    @Test("A member found across the project in another type may be overridden; one in its own type may not")
    func overridden() {
        let declaration = MemberDeclaration(
            name: "hook",
            kind: .method,
            start: BufferPosition(line: 0, column: 0),
            end: BufferPosition(line: 0, column: 4),
            container: "JobUtils",
            verdict: .check,
            mayOverride: true
        )
        let own = WorkspaceSymbol(name: "hook", kind: .method, containerName: "App\\JobUtils")
        let parent = WorkspaceSymbol(name: "hook()", kind: .method, containerName: "App\\Base")
        let other = WorkspaceSymbol(name: "hooks", kind: .method, containerName: "App\\Base")
        #expect(!ProjectUsage.mayBeOverridden(by: declaration, symbol: own))
        #expect(ProjectUsage.mayBeOverridden(by: declaration, symbol: parent))
        #expect(!ProjectUsage.mayBeOverridden(by: declaration, symbol: other))
    }

    @Test("The flat list of SymbolInformation nests by which declaration holds which")
    func flatSymbols() {
        func place(_ line: Int, _ start: Int, _ endLine: Int, _ end: Int) -> JSONValue {
            [
                "uri": "file:///a.php",
                "range": [
                    "start": ["line": .number(Double(line)), "character": .number(Double(start))],
                    "end": ["line": .number(Double(endLine)), "character": .number(Double(end))],
                ],
            ]
        }
        let answer: JSONValue = [
            ["name": "Job", "kind": 5, "location": place(1, 0, 9, 1)],
            ["name": "LIMIT", "kind": 14, "location": place(3, 4, 3, 30)],
            ["name": "Other", "kind": 5, "location": place(10, 0, 12, 1)],
        ]
        let symbols = DocumentSymbol.symbols(from: answer)
        #expect(symbols.map(\.name) == ["Job", "Other"])
        #expect(symbols.first?.children.map(\.name) == ["LIMIT"])
    }
}
