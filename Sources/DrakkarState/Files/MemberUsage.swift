import DrakkarCore
import Observation

@Observable
package final class MemberUsage {
    package internal(set) var unused: [EditorDiagnostic] = []

    /// The zero-based lines the editor shows; declarations on them are asked about first, and none
    /// before the editor shows the file.
    @ObservationIgnored var visibleLines: ClosedRange<Int>?
    /// The pending or running look for unused members, after a pause in typing or scrolling.
    @ObservationIgnored var task: Task<Void, Never>?
    /// Looks for unused members; only the newest one's end counts.
    @ObservationIgnored var looks = LatestWins()
    /// True while a look asks the server: it takes up lines scrolled to meanwhile by itself.
    @ObservationIgnored var isLooking = false
    /// The last answer for each declaration, by ``MemberDeclaration/key``: whether the project uses it.
    ///
    /// An edit or a save keeps it, so the marks hold until a new answer replaces them.
    @ObservationIgnored var answers: [String: Bool] = [:]
    /// The declarations answered since the last edit of the file or save of any file of the project.
    @ObservationIgnored var fresh: Set<String> = []
    /// Words edits of the file wrote or took away since the last look that finished: declarations
    /// off screen of these names are asked again, others keep their answers until shown.
    @ObservationIgnored var editedWords: Set<String> = []
    /// True when every declaration off screen is asked again: the server is new or read the project again.
    @ObservationIgnored private(set) var rechecksAll = false

    /// Moves the unused members' marks with a change of the text, until the next look.
    ///
    /// The marks the change cut into go. The answers stay until asked again: the change may have
    /// added or removed a use.
    func move(from old: String, to text: String) {
        outdate()
        if !answers.isEmpty { editedWords.formUnion(FileLanguageServers.words(changedFrom: old, to: text)) }
        guard !unused.isEmpty else { return }
        let moved = FileLanguageServers.diagnostics(unused, from: old, to: text)
        if moved != unused { unused = moved }
    }

    /// Takes every answer for one about an older text or project; they mark the declarations until
    /// asked again. `everywhere` asks about the ones off screen again too, not only those shown.
    func outdate(everywhere: Bool = false) {
        fresh = []
        if everywhere { rechecksAll = true }
    }

    func take(_ isUsed: Bool, for key: String) {
        answers[key] = isUsed
        fresh.insert(key)
    }

    /// Notes that no declaration is left to ask about: the edits so far count as checked.
    func allAsked() {
        editedWords = []
        rechecksAll = false
    }

    func forget() {
        task?.cancel()
        answers = [:]
        fresh = []
        allAsked()
        if !unused.isEmpty { unused = [] }
    }
}
