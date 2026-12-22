/// What the branch of a New workspace form is made of, and how its project answers for it.
@MainActor
package protocol BranchCheckInput {
    var name: String? { get }
    func problem(in project: any NewWorkspaceProject) async -> BranchNameProblem?
    func freeName(_ name: String, in project: any NewWorkspaceProject) async -> String?
}

/// The check of the branch in a New workspace form; an answer for fields that changed meanwhile is dropped.
@MainActor
package final class BranchCheck<Input: BranchCheckInput & Equatable> {
    /// What the last check found for an input; "Use …" offers `suggestion`.
    private struct Found {
        var input: Input
        var problem: BranchNameProblem?
        var suggestion: String?
    }

    private static var delay: Duration { .milliseconds(250) }

    private weak var project: (any NewWorkspaceProject)?
    /// What the fields hold now, `nil` once the form is gone.
    private let input: () -> Input?
    private let onFound: () -> Void
    /// The problem of the branch last checked, with what it was checked for.
    private var found: Found?
    private var task: Task<Void, Never>?
    private var isSubmitting = false
    private var isStopped = false

    /// Creates the check of what `input` reads; `onFound` runs once a check has an answer for it.
    package init(project: (any NewWorkspaceProject)?, input: @escaping () -> Input?, onFound: @escaping () -> Void) {
        self.project = project
        self.input = input
        self.onFound = onFound
    }

    /// The free name the last check found.
    package var suggestion: String? { found?.suggestion }

    /// The problem of the branch in the fields; `nil` while it is being checked or when it can be used.
    package var problem: (problem: BranchNameProblem, suggestion: String?)? {
        guard let found, found.input == input(), let problem = found.problem else { return nil }
        return (problem, found.suggestion)
    }

    /// Checks the branch once typing pauses: git is asked for the branch list each time.
    package func schedule() {
        task?.cancel()
        guard let input = input(), input.name != nil else {
            found = nil
            return
        }
        task = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let project = self?.project else { return }
            let found = await Self.check(input, in: project)
            // Re-check after await: the fields may have changed or the form closed.
            guard !Task.isCancelled, let self, self.input() == input else { return }
            self.show(found)
        }
    }

    /// Checks the branch for Create, without waiting for typing to pause.
    ///
    /// - Returns: Whether the form may go on with the branch in its fields; false for a second ↵ while the first is
    ///   being checked, and when the branch cannot be used, the fields changed meanwhile or the form closed.
    package func submit() async -> Bool {
        guard project != nil, !isStopped, !isSubmitting else { return false }
        isSubmitting = true
        let isChecked = await checkNow()
        isSubmitting = false
        // Re-check after await: the form may have closed meanwhile.
        return isChecked && !isStopped && problem == nil
    }

    /// Checks the branch in the fields unless that is done.
    ///
    /// - Returns: False when the fields changed meanwhile or the form closed.
    private func checkNow() async -> Bool {
        guard let input = input() else { return false }
        guard input.name != nil, found?.input != input, let project else { return true }
        task?.cancel()
        let found = await Self.check(input, in: project)
        // Re-check after await: the fields may have changed or the form closed.
        guard self.input() == input, self.project != nil else { return false }
        show(found)
        return true
    }

    /// Stops a check still waiting; the form is closing.
    package func stop() {
        isStopped = true
        task?.cancel()
        task = nil
    }

    private static func check(_ input: Input, in project: any NewWorkspaceProject) async -> Found {
        let problem = await input.problem(in: project)
        var suggestion: String?
        switch problem {
        case .taken, .takenIn:
            if let name = input.name {
                suggestion = await input.freeName(name, in: project)
            }
        case .noLetters, .invalid, nil:
            break
        }
        return Found(input: input, problem: problem, suggestion: suggestion)
    }

    private func show(_ found: Found) {
        self.found = found
        onFound()
    }
}
