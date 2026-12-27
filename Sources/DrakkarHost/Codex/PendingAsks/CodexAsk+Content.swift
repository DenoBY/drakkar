import DrakkarModel

extension CodexAsk {
    init?(_ method: String, _ parameters: JSONValue, in folder: String?, changes: [JSONValue]?) {
        let fields = (parameters.objectValue ?? [:]).filter { $0.value != .null }
        switch method {
        case "item/commandExecution/requestApproval": self.init(command: fields, in: folder)
        case "item/fileChange/requestApproval": self.init(edits: fields, changes)
        case "item/tool/requestUserInput": self.init(questions: fields)
        default: return nil
        }
    }

    /// Fields that name the request, not what it is about.
    private static let addresses: Set<String> = ["threadId", "turnId", "itemId", "approvalId", "startedAtMs"]

    // MARK: - Commands

    private init?(command fields: [String: JSONValue], in folder: String?) {
        guard let command = fields["command"]?.stringValue, !command.isEmpty,
            fields["kind"].map({ $0 == "command" }) ?? true
        else { return nil }
        let decisions = fields["availableDecisions"]?.arrayValue ?? ["accept"]
        // The amendments are among the decisions; the actions are Codex's guess at the command.
        let told = Self.addresses.union([
            "kind", "command", "reason", "commandActions", "availableDecisions", "proposedExecpolicyAmendment",
            "proposedNetworkPolicyAmendments",
        ])
        var rest = fields.filter { !told.contains($0.key) }
        if rest["cwd"]?.stringValue == folder { rest["cwd"] = nil }
        if rest["environmentId"] == "local" { rest["environmentId"] = nil }
        let line = Self.line(of: command)
        let subject: PendingAsk.Subject
        if rest.isEmpty {
            subject = .command(PendingAsk.Text(VisibleText.of(line)))
        } else {
            rest["command"] = .string(line)
            subject = .text(PendingAsk.Text(VisibleText.of(rest)))
        }
        let given = decisions.enumerated().map { CodexDecision(id: String($0.offset), $0.element) }
        request = .command(given)
        content = .permission(
            PendingAsk.Permission(
                tool: CodexTools.shell,
                purpose: Self.purpose(fields),
                subject: subject,
                suggestions: given.compactMap(\.shown)
            )
        )
    }

    private static func purpose(_ fields: [String: JSONValue]) -> String? {
        fields["reason"]?.stringValue.map(VisibleText.of)
    }

    /// A shell from any other place stays in sight: it may be anything.
    static func line(of command: String) -> String {
        command.prefixMatch(of: #/\/(usr\/)?bin\/(ba|z)?sh -l?c /#) == nil ? command : ShellLine.inner(of: command)
    }

    // MARK: - Edits

    private init?(edits fields: [String: JSONValue], _ changes: [JSONValue]?) {
        guard Self.addresses.union(["reason"]).isSuperset(of: fields.keys), let changes, !changes.isEmpty else {
            return nil
        }
        let files = changes.enumerated().compactMap { Self.edit($0.element, id: String($0.offset)) }
        guard files.count == changes.count else { return nil }
        request = .edits
        content = .permission(
            PendingAsk.Permission(
                tool: CodexTools.shownTitle(CodexTools.patch),
                purpose: Self.purpose(fields),
                subject: .edits(PendingAsk.Edits(files))
            )
        )
    }

    private static func edit(_ change: JSONValue, id: String) -> FileEdit? {
        guard let path = change["path"]?.stringValue, !path.isEmpty, let diff = change["diff"]?.stringValue else {
            return nil
        }
        let kind = change["kind"]?["type"]?.stringValue
        let patch: EditPatch
        var note: String?
        switch kind {
        case "add":
            patch = EditPatch(writing: diff, over: nil)
        case "delete":
            patch = EditPatch(writing: "", over: diff)
            note = "Delete the file"
        case "update":
            guard let update = self.patch(ofUpdate: diff, movedTo: change["kind"]?["move_path"]?.stringValue) else {
                return nil
            }
            patch = update
            note = change["kind"]?["move_path"]?.stringValue.map { "Move to \($0)" }
        default:
            return nil
        }
        let heading = note.map {
            Hunk(oldStart: 0, oldCount: 0, newStart: 0, newCount: 0, header: VisibleText.of($0), lines: [])
        }
        return FileEdit(
            id: id,
            displayName: kind == "add" ? "Write" : kind == "delete" ? "Delete" : "Update",
            path: VisibleText.of(path),
            hunks: [heading].compactMap(\.self) + patch.hunks,
            additions: patch.additions,
            deletions: patch.deletions,
            createsFile: kind == "add"
        )
    }

    /// Codex tells a move once more after the diff, in words.
    private static func patch(ofUpdate diff: String, movedTo place: String?) -> EditPatch? {
        guard let place else { return diff.isEmpty ? nil : EditPatch(wholeUnified: diff) }
        let words = "\n\nMoved to: \(place)"
        guard diff.hasSuffix(words) else { return nil }
        return EditPatch(wholeUnified: String(diff.dropLast(words.count)))
    }

    // MARK: - Questions

    private init?(questions fields: [String: JSONValue]) {
        guard Self.addresses.union(["questions", "isBlocking", "autoResolutionMs"]).isSuperset(of: fields.keys),
            let list = fields["questions"]?.arrayValue, !list.isEmpty
        else { return nil }
        let forms = list.compactMap(CodexQuestionForm.init)
        guard forms.count == list.count, Set(forms.map(\.id)).count == list.count else { return nil }
        request = .questions(forms)
        content = .questions(forms.map(\.shown))
    }
}
