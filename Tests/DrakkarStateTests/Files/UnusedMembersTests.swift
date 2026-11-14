import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Members the project does not use", .hangGuard)
struct UnusedMembersTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let servers = RestartingServers()

    /// A class whose first two constants are on screen and whose last is below the first screen.
    private static let text =
        "class Job:\n    LIMIT = 1\n    USED = 2\n    FRAMEWORK = 3\n"
        + (1...40).map { "    X\($0) = \($0)\n" }.joined() + "    LATE = 4\n"

    private static func constant(
        _ name: String,
        line: Int,
        verdict: MemberDeclaration.Verdict = .check,
        isNamedElsewhere: Bool = false
    ) -> MemberDeclaration {
        MemberDeclaration(
            name: name,
            kind: .constant,
            start: BufferPosition(line: line, column: 4),
            end: BufferPosition(line: line, column: 4 + name.utf16.count),
            container: "Job",
            verdict: verdict,
            isNamedElsewhere: isNamedElsewhere
        )
    }

    private func openReady(_ declarations: [MemberDeclaration], used: Set<String>) async -> (FilesStore, EditorDocument)
    {
        let project = await harness.open()
        project.allowLanguageServers()
        servers.declarations.withLock { $0 = declarations }
        servers.usedNames.withLock { $0 = used }
        let servers = servers
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(project.main.path.appending(path: "a.py"), Self.text)
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        return (store, document)
    }

    private var asked: [String] { servers.current?.referenceRequests.withLock { $0 } ?? [] }

    @Test("Each member nothing uses is marked once the server answers, off screen too; used and excluded ones are not")
    func marksUnused() async {
        let (store, document) = await openReady(
            [
                Self.constant("LIMIT", line: 1),
                Self.constant("USED", line: 2),
                Self.constant("FRAMEWORK", line: 3, verdict: .excluded(.annotated)),
                Self.constant("LATE", line: 44),
            ],
            used: ["USED"]
        )
        // Nothing is asked before the editor says which lines it shows.
        try? await Task.sleep(for: FilesStore.scrollUsageDelay * 2)
        #expect(asked.isEmpty)
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { document.unusedMembers.count == 2 })
        #expect(
            document.unusedMembers.map(\.message) == [
                "Constant 'LIMIT' is never used in the project", "Constant 'LATE' is never used in the project",
            ]
        )
        #expect(document.unusedMembers.map(\.tags) == [[.unnecessary], [.unnecessary]])
        #expect(document.unusedMembers.map(\.severity) == [.hint, .hint])
        #expect(asked.sorted() == ["LATE", "LIMIT", "USED"])

        // A scroll finds the answers there already: nothing is asked again.
        store.editorShows(document, lines: 30...44)
        try? await Task.sleep(for: FilesStore.scrollUsageDelay * 2)
        #expect(asked.count == 3)
        #expect(document.unusedMembers.count == 2)
    }

    @Test("Members on screen go first, then the nearest off screen; an old off-screen answer only if the edit named it")
    func askingOrder() {
        let document = EditorDocument(copy: URL(filePath: "/p"), path: "a.py")
        let declarations = [
            Self.constant("TOP", line: 1), Self.constant("FAR", line: 90), Self.constant("SHOWN", line: 25),
            Self.constant("NEAR", line: 10), Self.constant("BELOW", line: 33),
            Self.constant("FRAMEWORK", line: 26, verdict: .excluded(.annotated)),
        ]
        func order() -> [String] {
            var asking: Set<String> = []
            var names: [String] = []
            while let next = FilesStore.nextToAsk(declarations, in: document, skipping: asking) {
                names.append(next.name)
                asking.insert(next.key)
            }
            return names
        }
        #expect(order().isEmpty)
        document.visibleLines = 20...30
        #expect(order() == ["SHOWN", "BELOW", "NEAR", "TOP", "FAR"])

        for declaration in declarations {
            document.usage[declaration.key] = false
            document.freshUsage.insert(declaration.key)
        }
        #expect(order().isEmpty)
        document.outdateUsage()
        document.editedWords = ["FAR"]
        #expect(order() == ["SHOWN", "FAR"])
        document.outdateUsage(everywhere: true)
        #expect(order() == ["SHOWN", "BELOW", "NEAR", "TOP", "FAR"])
    }

    @Test("An edit keeps every mark until new answers come, and asks about one off screen again when it names it")
    func editKeepsMarks() async {
        harness.settings.current.withLock { $0.autosave = false }
        let (store, document) = await openReady(
            [Self.constant("LIMIT", line: 1), Self.constant("LATE", line: 44)],
            used: []
        )
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { document.unusedMembers.count == 2 })
        let session = servers.current
        session?.holdsReferences.withLock { $0 = true }
        store.edited(document, text: Self.text + "\n")
        #expect(await eventually { asked.count == 3 })
        #expect(asked.last == "LIMIT")
        #expect(document.unusedMembers.count == 2)
        session?.releaseReferences()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(asked.count == 3)
        #expect(document.unusedMembers.count == 2)

        session?.used.withLock { $0 = ["LATE"] }
        store.edited(document, text: Self.text + "\n    print(LATE)\n")
        #expect(
            await eventually {
                document.unusedMembers.map(\.message) == ["Constant 'LIMIT' is never used in the project"]
            }
        )
        #expect(asked.dropFirst(3).sorted() == ["LATE", "LIMIT"])
    }

    @Test("An edit moves the marks at once and asks again after a pause; a save of any file asks again")
    func editAndSave() async {
        // Autosave is due 0.2 s after the look the edit asks for and, on a busy machine, comes first:
        // its save puts that look off, and the save below has nothing to write and asks nothing.
        harness.settings.current.withLock { $0.autosave = false }
        let (store, document) = await openReady([Self.constant("LIMIT", line: 1)], used: [])
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { document.unusedMembers.count == 1 })
        store.edited(document, text: "\n" + Self.text)
        #expect(document.unusedMembers.first?.start.line == 2)
        #expect(await eventually { asked.count == 2 })
        await store.save(document)
        #expect(await eventually { asked.count == 3 })
    }

    @Test("An edit that takes away a member's last use in the file fades it after the pause, before any save")
    func editTakesUseAway() async {
        harness.settings.current.withLock { $0.autosave = false }
        let (store, document) = await openReady([Self.constant("LIMIT", line: 1)], used: ["LIMIT"])
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { asked.count == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(document.unusedMembers.isEmpty)

        servers.current?.used.withLock { $0 = [] }
        store.edited(document, text: Self.text + "\n")
        #expect(await eventually { asked.count == 2 })
        #expect(
            await eventually {
                document.unusedMembers.map(\.message) == ["Constant 'LIMIT' is never used in the project"]
            }
        )
        #expect(document.isDirty)
    }

    @Test("Code changed on disk asks again; a change in .git or to a file of another kind does not")
    func diskChange() async {
        let (store, document) = await openReady([Self.constant("LIMIT", line: 1)], used: [])
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { document.unusedMembers.count == 1 })
        store.projectFilesChanged([
            FileEvent(path: "/p/.git/index.py", flags: .modified),
            FileEvent(path: "/p/build/a.o", flags: .created),
            FileEvent(path: "/p/b.py", flags: [.created, .isDirectory]),
        ])
        try? await Task.sleep(for: FilesStore.scrollUsageDelay * 2)
        #expect(asked.count == 1)
        store.projectFilesChanged([FileEvent(path: "/p/b.py", flags: .modified)])
        #expect(await eventually { asked.count == 2 })
    }

    @Test("A server that finds no uses of a name the file writes again marks nothing: it has not read the project")
    func blindServer() async {
        let (store, document) = await openReady(
            [Self.constant("LIMIT", line: 1, isNamedElsewhere: true), Self.constant("USED", line: 2)],
            used: []
        )
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { asked.count == 2 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(document.unusedMembers.isEmpty)
    }

    @Test("sourcekit-lsp without an index finds no references even inside the file: its Swift file marks nothing")
    func swiftWithoutIndex() throws {
        // The file and the symbols as sourcekit-lsp listed them in a probe, where every member had no references.
        let text = """
            public protocol Locker { func lock() }

            open class Base { open func hook() {} }

            public final class JobUtils: Base, Locker {
                public static let lockInfinite = -1
                public static let lockNowait = 0
                public override init() {}
                public func lock() {}
                public override func hook() { _ = JobUtils.lockInfinite }
                public func unusedMethod() {}
            }
            """
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func symbol(_ name: String, _ kind: SymbolKind, line: Int, children: [DocumentSymbol] = []) -> DocumentSymbol {
            let word = name.prefix { $0 != "(" }
            let column =
                lines[line].range(of: word).map {
                    lines[line].utf16.distance(from: lines[line].startIndex, to: $0.lowerBound)
                } ?? 0
            let range = LSPRange(
                start: LSPPosition(line: line, character: column),
                end: LSPPosition(line: line, character: column + word.utf16.count)
            )
            return DocumentSymbol(name: name, kind: kind, range: range, selectionRange: range, children: children)
        }
        let symbols = [
            symbol("Locker", .interface, line: 0, children: [symbol("lock()", .method, line: 0)]),
            symbol("Base", .class, line: 2, children: [symbol("hook()", .method, line: 2)]),
            symbol(
                "JobUtils",
                .class,
                line: 4,
                children: [
                    symbol("lockInfinite", .property, line: 5),
                    symbol("lockNowait", .property, line: 6),
                    symbol("init()", .constructor, line: 7),
                    symbol("lock()", .method, line: 8),
                    symbol("hook()", .method, line: 9),
                    symbol("unusedMethod()", .method, line: 10),
                ]
            ),
        ]
        let language = try #require(SyntaxLanguage.forPath("A.swift"))
        let found = ProjectUsage.declarations(in: symbols, text: text, language: language, encoding: .utf16)
        let checked = found.filter { $0.verdict == .check }
        #expect(checked.map(\.name) == ["hook", "lockInfinite", "lockNowait", "lock", "unusedMethod"])
        #expect(checked.filter(\.isNamedElsewhere).map(\.name) == ["hook", "lockInfinite", "lock"])
        let usage = Dictionary(checked.map { ($0.key, false) }) { first, _ in first }
        #expect(FilesStore.unusedMembers(found, usage: usage).isEmpty)
    }

    @Test(
        "sourcekit-lsp is asked about Swift members only once a build has indexed the project",
        arguments: [false, true]
    )
    func swiftIndex(indexed: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "drakkar-index-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appending(path: indexed ? ".build/debug/index/store" : ".build/debug"),
            withIntermediateDirectories: true
        )
        let servers = RestartingServers(
            key: LanguageServerKey(language: "swift", root: root.path(percentEncoded: false))
        )
        servers.declarations.withLock { $0 = [Self.constant("LIMIT", line: 1)] }
        let project = await harness.open()
        project.allowLanguageServers()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in servers })
        )
        files.put(project.main.path.appending(path: "Job.swift"), Self.text)
        let document = store.open("Job.swift", in: project.main.path)
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        store.editorShows(document, lines: 0...20)
        let asked = { servers.current?.referenceRequests.withLock { $0 } ?? [] }
        if indexed {
            #expect(await eventually { document.unusedMembers.count == 1 })
            #expect(asked() == ["LIMIT"])
        } else {
            try? await Task.sleep(for: FilesStore.scrollUsageDelay * 2)
            #expect(asked().isEmpty)
            #expect(document.unusedMembers.isEmpty)
        }
    }

    @Test(
        "A method an implementation search finds nothing under is kept while a parent type has one of its name, faded once none has",
        arguments: [("Base", false), ("Job", true)]
    )
    func overrideFoundByName(container: String, faded: Bool) async {
        let run = MemberDeclaration(
            name: "run",
            kind: .method,
            start: BufferPosition(line: 1, column: 4),
            end: BufferPosition(line: 1, column: 7),
            container: "Job",
            verdict: .check,
            mayOverride: true
        )
        let (store, document) = await openReady([run], used: [])
        servers.current?.implementationAnswer.withLock { $0 = [] }
        servers.current?.symbolAnswer.withLock {
            $0 = [WorkspaceSymbol(name: "run", kind: .method, containerName: container)]
        }
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { asked == ["run"] })
        if faded {
            #expect(await eventually { document.unusedMembers.count == 1 })
        } else {
            try? await Task.sleep(for: .milliseconds(100))
            #expect(document.unusedMembers.isEmpty)
        }
    }

    @Test("Revoke takes the marks away")
    func revokeClears() async {
        let (store, document) = await openReady([Self.constant("LIMIT", line: 1)], used: [])
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { document.unusedMembers.count == 1 })
        await store.languageServersRevoked()
        #expect(document.unusedMembers.isEmpty)
    }
}
