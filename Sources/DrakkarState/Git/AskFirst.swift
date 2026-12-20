import DrakkarModel
import Observation

/// The question asked before a stopped merge or rebase is ended, or its conflicts resolved, naming what is lost.
package enum StopQuestion: Sendable, Hashable {
    /// Abort: undoes `operation`; `changes` are the files changed since the stop beyond its own, `nil` when not
    /// counted.
    case abort(GitOperation, changes: Int?)
    /// Skip commit: leaves out the commit the rebase `operation` stopped on.
    case skip(GitOperation, changes: Int?)
    /// A resolution of Conflicts that removes work no side keeps.
    case choice(ConflictQuestion)
}

/// The two ways out of a stop that ask first: both lose the changes since it.
package enum OperationExit: Sendable, Hashable {
    case abort
    case skip
}

extension StopQuestion {
    /// The question before `exit` ends `operation`, which loses `changes`.
    package init(exit: OperationExit, operation: GitOperation, changes: Int?) {
        switch exit {
        case .abort: self = .abort(operation, changes: changes)
        case .skip: self = .skip(operation, changes: changes)
        }
    }
}

/// What the read before an action of ``AskFirst`` came to.
package enum AskFirstReading<Answer: Sendable>: Sendable {
    /// Nothing to ask: the action runs at once with the answer.
    case proceed(Answer)
    /// The question to ask: the action runs with the answer once the user confirms it.
    case ask(StopQuestion, Answer)
    /// Nothing runs.
    case drop
}

/// Shows the questions of an ``AskFirst``.
package protocol AskFirstDelegate: AnyObject {
    /// Shows `question`; `confirm` runs only when the user confirms it.
    func askFirst(_ askFirst: AskFirst, ask question: StopQuestion, confirm: @escaping @MainActor () -> Void)
}

/// Ask, then run: reads what an action would ask first, runs it at once when it asks nothing, and otherwise only
/// once the user confirms the question its delegate shows.
///
/// A press while the question is read does nothing: it would read again and ask twice.
@Observable
package final class AskFirst {
    /// True while the question is read.
    package private(set) var isReading = false
    @ObservationIgnored package weak var delegate: (any AskFirstDelegate)?

    package init() {}

    /// Reads what to ask with `read`, then runs `run` with its answer: at once, after the question, or not at all.
    ///
    /// - Returns: The read and, when nothing is asked, the run; `nil` while another question is read.
    @discardableResult
    package func perform<Answer: Sendable>(
        read: @escaping () async -> AskFirstReading<Answer>,
        run: @escaping (Answer) async -> Void
    ) -> Task<Void, Never>? {
        guard !isReading else { return nil }
        isReading = true
        return Task {
            let reading = await read()
            isReading = false
            switch reading {
            case .proceed(let answer):
                await run(answer)
            case .ask(let question, let answer):
                delegate?.askFirst(self, ask: question) { Task { await run(answer) } }
            case .drop:
                break
            }
        }
    }

    /// Abort of the stop shown: at once when `question` reads `nil`, else after the question about the stop it
    /// names, which `abort` then undoes.
    @discardableResult
    package func abort(
        shown: GitOperation,
        question: @escaping () async -> ConflictsQuestion?,
        abort: @escaping (GitOperation) async -> Void
    ) -> Task<Void, Never>? {
        perform(
            read: {
                guard let asked = await question() else { return .proceed(shown) }
                return .ask(.abort(asked.operation, changes: asked.changes), asked.operation)
            },
            run: abort
        )
    }

    /// Abort of the stop Conflicts shows: at once when `question` reads `nil`, else after the question.
    @discardableResult
    package func abort(
        question: @escaping () async -> ConflictsQuestion?,
        abort: @escaping () async -> Void
    ) -> Task<Void, Never>? {
        perform(
            read: {
                guard let asked = await question() else { return .proceed(()) }
                return .ask(.abort(asked.operation, changes: asked.changes), ())
            },
            run: abort
        )
    }

    /// Skip commit: at once when `question` reads `nil`, else after the question.
    @discardableResult
    package func skip(
        question: @escaping () async -> ConflictsQuestion?,
        skip: @escaping () async -> Void
    ) -> Task<Void, Never>? {
        perform(
            read: {
                guard let asked = await question() else { return .proceed(()) }
                return .ask(.skip(asked.operation, changes: asked.changes), ())
            },
            run: skip
        )
    }

    /// A resolution of Conflicts: nothing when `choice` reads `nil`, at once when the choice asks nothing, else
    /// after its question.
    @discardableResult
    package func resolve(
        choice: @escaping () async -> ConflictsChoice?,
        resolve: @escaping (ConflictsChoice) async -> Void
    ) -> Task<Void, Never>? {
        perform(
            read: {
                guard let read = await choice() else { return .drop }
                guard let question = read.question else { return .proceed(read) }
                return .ask(.choice(question), read)
            },
            run: resolve
        )
    }
}
