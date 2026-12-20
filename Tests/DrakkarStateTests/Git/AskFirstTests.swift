import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState

@MainActor
@Suite("Ask, then run")
struct AskFirstTests {
    private final class Asker: AskFirstDelegate {
        var questions: [StopQuestion] = []
        var confirms: [@MainActor () -> Void] = []

        func askFirst(_ askFirst: AskFirst, ask question: StopQuestion, confirm: @escaping @MainActor () -> Void) {
            questions.append(question)
            confirms.append(confirm)
        }
    }

    private final class Runs {
        var values: [String] = []
    }

    private static func stop(_ incoming: String, kind: GitOperation.Kind = .merge) -> GitOperation {
        GitOperation(
            kind: kind,
            branch: "fix",
            incoming: incoming,
            incomingCommit: "c-\(incoming)",
            unmergedPaths: [],
            conflictedPaths: []
        )
    }

    private static let question = ConflictQuestion(title: "Delete a.txt?", lead: "Lost.", button: "Delete")

    @Test("Without a question the action runs at once, and nothing is asked")
    func proceed() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let runs = Runs()
        await askFirst.perform(read: { .proceed("a") }, run: { runs.values.append($0) })?.value
        #expect(runs.values == ["a"])
        #expect(asker.questions.isEmpty)
    }

    @Test("With a question the action waits for the confirm, then runs with the answer read")
    func askThenRun() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let runs = Runs()
        let shown = Self.stop("main")
        await askFirst.perform(read: { .ask(.abort(shown, changes: 2), "b") }, run: { runs.values.append($0) })?.value
        #expect(asker.questions == [.abort(shown, changes: 2)])
        #expect(runs.values.isEmpty)
        asker.confirms.first?()
        #expect(await eventually { runs.values == ["b"] })
    }

    @Test("A drop asks and runs nothing")
    func drop() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let runs = Runs()
        await askFirst.perform(read: { AskFirstReading<String>.drop }, run: { runs.values.append($0) })?.value
        #expect(asker.questions.isEmpty)
        #expect(runs.values.isEmpty)
    }

    @Test("Without the delegate, as once the view went, a question runs nothing")
    func delegateGone() async {
        let askFirst = AskFirst()
        do {
            let asker = Asker()
            askFirst.delegate = asker
        }
        let runs = Runs()
        await askFirst.perform(read: { .ask(.choice(Self.question), "c") }, run: { runs.values.append($0) })?.value
        #expect(askFirst.delegate == nil)
        #expect(runs.values.isEmpty)
    }

    @Test("Abort undoes the stop shown when it asks nothing, else the one its question names")
    func abort() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let shown = Self.stop("main")
        let named = Self.stop("develop")
        var aborted: [GitOperation] = []
        await askFirst.abort(shown: shown, question: { nil }, abort: { aborted.append($0) })?.value
        #expect(aborted == [shown])
        #expect(asker.questions.isEmpty)
        await askFirst.abort(
            shown: shown,
            question: { ConflictsQuestion(operation: named, changes: 3) },
            abort: { aborted.append($0) }
        )?.value
        #expect(asker.questions == [.abort(named, changes: 3)])
        asker.confirms.first?()
        #expect(await eventually { aborted == [shown, named] })
    }

    @Test("Abort and Skip of Conflicts ask their own questions")
    func abortAndSkip() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let rebase = Self.stop("main", kind: .rebase(step: 1, total: 2))
        var ran: [String] = []
        await askFirst.abort(question: { nil }, abort: { ran.append("abort") })?.value
        await askFirst.skip(question: { nil }, skip: { ran.append("skip") })?.value
        #expect(ran == ["abort", "skip"])
        await askFirst.abort(
            question: { ConflictsQuestion(operation: rebase, changes: nil) },
            abort: { ran.append("abort") }
        )?.value
        await askFirst.skip(
            question: { ConflictsQuestion(operation: rebase, changes: 1) },
            skip: { ran.append("skip") }
        )?.value
        #expect(asker.questions == [.abort(rebase, changes: nil), .skip(rebase, changes: 1)])
        #expect(ran == ["abort", "skip"])
        asker.confirms.last?()
        #expect(await eventually { ran == ["abort", "skip", "skip"] })
    }

    @Test("A resolution runs nothing without a choice, at once without a question, else after its question")
    func resolve() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let quiet = ConflictsChoice(resolve: .accept(.branch), operation: nil, synced: ["a"], texts: [], picks: [])
        var asking = quiet
        asking.question = Self.question
        var resolved: [ConflictsChoice] = []
        await askFirst.resolve(choice: { nil }, resolve: { resolved.append($0) })?.value
        #expect(resolved.isEmpty)
        await askFirst.resolve(choice: { quiet }, resolve: { resolved.append($0) })?.value
        #expect(resolved == [quiet])
        await askFirst.resolve(choice: { asking }, resolve: { resolved.append($0) })?.value
        #expect(asker.questions == [.choice(Self.question)])
        #expect(resolved == [quiet])
        asker.confirms.first?()
        #expect(await eventually { resolved == [quiet, asking] })
    }

    @Test("A second press while the question is read reads and asks nothing more")
    func oncePerRead() async {
        let asker = Asker()
        let askFirst = AskFirst()
        askFirst.delegate = asker
        let gate = Latch()
        var reads = 0
        let read: () async -> AskFirstReading<String> = {
            reads += 1
            await gate.wait()
            return .ask(.abort(Self.stop("main"), changes: nil), "a")
        }
        let first = askFirst.perform(read: read, run: { _ in })
        #expect(await eventually { reads == 1 })
        #expect(askFirst.isReading)
        let second = askFirst.perform(read: read, run: { _ in })
        gate.open()
        await first?.value
        await second?.value
        #expect(second == nil)
        #expect(reads == 1)
        #expect(asker.questions.count == 1)
        #expect(!askFirst.isReading)
    }
}
