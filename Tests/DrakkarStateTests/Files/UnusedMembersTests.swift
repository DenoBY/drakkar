import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Members the project does not use", .timeLimit(.minutes(1)))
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

    private func openReady(_ declarations: [MemberDeclaration], used: Set<String>) async -> (FilesStore, EditorDocument) {
        let project = await harness.open()
        project.allowLanguageServers()
        servers.declarations.withLock { $0 = declarations }
        servers.usedNames.withLock { $0 = used }
        let servers = servers
        let store = FilesStore(project: project, services: FilesServices(files: files, languageServers: { _ in servers }))
        files.put(project.main.path.appending(path: "a.py"), Self.text)
        let document = store.open("a.py", in: project.main.path)
        #expect(await eventually { document.languageStatus == .ready("pyright") })
        return (store, document)
    }

    private var asked: [String] { servers.current?.referenceRequests.withLock { $0 } ?? [] }

    @Test("Members on screen nothing uses are marked once the server answers; used, excluded and off-screen ones are not")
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
        #expect(await eventually { !document.unusedMembers.isEmpty })
        #expect(document.unusedMembers.map(\.message) == ["Constant 'LIMIT' is never used in the project"])
        #expect(document.unusedMembers.map(\.tags) == [[.unnecessary]])
        #expect(document.unusedMembers.map(\.severity) == [.hint])
        #expect(asked == ["LIMIT", "USED"])

        // Lines seen before keep their answers: only the new declaration is asked about.
        store.editorShows(document, lines: 30...44)
        #expect(await eventually { document.unusedMembers.count == 2 })
        #expect(asked == ["LIMIT", "USED", "LATE"])
    }

    @Test("An edit moves the marks at once and asks again after a pause; a save of any file asks again")
    func editAndSave() async {
        let (store, document) = await openReady([Self.constant("LIMIT", line: 1)], used: [])
        store.editorShows(document, lines: 0...20)
        #expect(await eventually { document.unusedMembers.count == 1 })
        store.edited(document, text: "\n" + Self.text)
        #expect(document.unusedMembers.first?.start.line == 2)
        #expect(await eventually { asked.count == 2 })
        await store.save(document)
        #expect(await eventually { asked.count == 3 })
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
