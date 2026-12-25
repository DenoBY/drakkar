import DrakkarCore
import DrakkarModel
import Foundation

/// Takes flows of the format before flows were folders of the agents' own files into Claude Code's own: every such flow
/// was written for it.
///
/// - a rule → `rules/`, a "when the task fits" rule and a skill → `skills/`;
/// - a role → `claude/agents/`, a check, a command and a hook → `claude/hooks/` (``OldFlowHooks``);
/// - a set with any of the latter goes to `claude/` whole: its rule speaks of its checks. So does a skill with what only
///   Claude Code reads;
/// - what no agent has (``FlowLoss``) comes over off, and the page says what is lost.
package struct ClaudeOldFlows: OldFlows {
    private let reserved: [String]

    package init(reserved: [String] = ClaudeFlowPlugin.reservedNames) {
        self.reserved = reserved
    }

    package func isOld(_ folder: URL) -> Bool {
        OldFlowFolder.isOld(folder)
    }

    package func takeOver(_ folder: URL, unanswered: Set<String>) throws(OldFlowsFailure) -> TakenOverFlow {
        let old: OldFlowFolder
        do {
            old = try OldFlowFolder(folder, reserved: reserved)
        } catch {
            throw OldFlowsFailure(reason: error.reason)
        }
        let read = old.items.map { item in (item, line(of: item)) }
        let roles = Dictionary(read.compactMap { item, line in line.map { (item.id, $0) } }) { first, _ in first }
        var places = Places(reserved: reserved)
        for (_, line) in read {
            guard let line, let set = Self.set(of: line, roles), Self.isAgentsOwn(line) else { continue }
            places.agentsOwnSets.insert(set)
        }
        var flow = TakenOverFlow(name: old.manifest.name, groups: old.manifest.sets, others: old.others)
        flow.otherFields = old.manifest.otherFields
        var seen: Set<String> = []
        for (item, line) in read {
            // The first of two lines with one id worked; the other stays in the history with the old folder.
            guard seen.insert(item.id).inserted else { continue }
            var new = line.map { taken(over: $0, roles, &places) } ?? unread(item, &places)
            if item.isSkillFolder {
                if let target = Self.target(ofLink: item.url) {
                    flow.links[new.id] = target
                } else {
                    new.leftBehind = Self.leftBehind(in: item)
                }
            }
            if unanswered.contains(item.id) {
                new.enabled = false
                new.lost = .unanswered
            }
            flow.lines.append(new)
            flow.origins[new.id] = item.id
        }
        return flow
    }

    package func version(_ text: String, of id: String, at place: FlowPlace) -> FlowLine? {
        guard let line = try? OldFlowFile.parseLine(text, id: id, reserved: reserved),
            let contents = contents(of: line, at: place)
        else { return nil }
        return FlowLine(place, text: contents.text, files: contents.files)
    }

    // MARK: - Lines

    /// The line of `item`, a skill with the files of its folder; `nil` when it does not read.
    private func line(of item: OldFlowFolder.Item) -> OldFlowLine? {
        guard FlowSlug.isValid(item.id, reserved: reserved), let data = try? Data(contentsOf: item.file),
            var line = try? OldFlowFile.parseLine(data, id: item.id, reserved: reserved)
        else { return nil }
        guard item.isSkillFolder else { return line }
        guard case .skill(var skill) = line.kind, let files = Self.files(of: item) else { return nil }
        skill.files = files
        line.kind = .skill(skill)
        return line
    }

    private static func files(of item: OldFlowFolder.Item) -> [FlowLineFile]? {
        try? FlowLineFolder.read(item.url, mainFile: OldFlowFile.skillFileName).files
    }

    /// The hidden files and the links of a skill's folder, which no line has; `nil` when there are none.
    private static func leftBehind(in item: OldFlowFolder.Item) -> [String]? {
        guard let enumerator = FileManager.default.enumerator(atPath: PathKey.plain(item.url)) else { return nil }
        var left: [String] = []
        while let path = enumerator.nextObject() as? String {
            let name = path.split(separator: "/").last ?? ""
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            if type == .typeSymbolicLink {
                if path != OldFlowFile.skillFileName { left.append("\(path) (a link)") }
            } else if name.hasPrefix(".") {
                let isFolder = type == .typeDirectory
                if isFolder { enumerator.skipDescendants() }
                if name != ".DS_Store", !name.hasSuffix(".tmp") { left.append(isFolder ? path + "/" : path) }
            }
        }
        return left.isEmpty ? nil : left.sorted()
    }

    private func taken(over line: OldFlowLine, _ roles: [String: OldFlowLine], _ places: inout Places) -> FlowLine {
        let set = Self.set(of: line, roles)
        let kind: FlowPlace.Kind
        var name = line.id
        switch line.kind {
        case .rule, .plugin: kind = .rule
        case .ruleWhenFits: kind = .skill
        case .skill(let skill):
            kind = .skill
            name = skill.name
        case .role: kind = .subagent
        case .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook: kind = .hook
        }
        var place = FlowPlace(kind: kind, name: name)
        let readsLikeNoOther =
            kind == .skill
            && contents(of: line, at: place).map {
                SharedSkill.agentsOwn(in: $0.text, loading: ClaudeFlowDialect()) != nil
            } == true
        if readsLikeNoOther || Self.isAgentsOwn(line) || set.map(places.agentsOwnSets.contains) == true {
            place.agent = .claude
        }
        place = places.take(place)
        let contents = contents(of: line, at: place) ?? OldFlowHooks.Hook(text: "")
        var enabled = line.enabled && line.loss == nil
        if case .roleDone(let done) = line.kind { enabled = enabled && roles[done.role]?.enabled == true }
        return FlowLine(
            place,
            title: line.title,
            enabled: enabled,
            group: set,
            about: line.about,
            text: contents.text,
            files: contents.files,
            lost: line.loss
        )
    }

    /// The files `line` becomes at `place`.
    private func contents(of line: OldFlowLine, at place: FlowPlace) -> OldFlowHooks.Hook? {
        switch line.kind {
        case .rule(let text):
            return OldFlowHooks.Hook(text: text + "\n")
        case .ruleWhenFits(let when, let text):
            return OldFlowHooks.Hook(text: Self.markdown([("name", place.name), ("description", when)], text))
        case .skill(let skill):
            let text = Self.markdown([("name", place.name), ("description", skill.when)], skill.body)
            return OldFlowHooks.Hook(text: text, files: skill.files)
        case .role(let role):
            return OldFlowHooks.Hook(text: Self.subagent(role, named: place.name))
        case .plugin(let name):
            return OldFlowHooks.Hook(
                text:
                    "This flow loaded the plugin `\(name)`. Flows load no plugins now: install it in Claude Code itself, "
                    + "with `claude plugin`. The copy Drakkar loaded is still in its data folder, in "
                    + "\(ClaudeFlowPlugin.folderName)/claude/imported/.\n"
            )
        case .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook:
            return OldFlowHooks.hook(of: line, named: place.name)
        }
    }

    /// A line whose file did not read, off, with the text it had.
    private func unread(_ item: OldFlowFolder.Item, _ places: inout Places) -> FlowLine {
        let name =
            FlowSlug.isValid(item.id, reserved: reserved) ? item.id : FlowSlug.make(from: item.id, reserved: reserved)
        let kind: FlowPlace.Kind = item.isSkillFolder ? .skill : .rule
        let place = places.take(FlowPlace(agent: .claude, kind: kind, name: name))
        let text = (try? Data(contentsOf: item.file)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        let files = item.isSkillFolder ? Self.files(of: item) ?? [] : []
        return FlowLine(
            place,
            title: item.id,
            enabled: false,
            group: item.set,
            text: text,
            files: files,
            lost: .unreadable
        )
    }

    /// The set of `line`; a "when the role finishes" line was in its role's.
    private static func set(of line: OldFlowLine, _ lines: [String: OldFlowLine]) -> String? {
        guard case .roleDone(let done) = line.kind else { return line.set }
        return lines[done.role]?.set
    }

    /// Whether only Claude Code reads what `line` becomes, whatever set it is in.
    private static func isAgentsOwn(_ line: OldFlowLine) -> Bool {
        switch line.kind {
        case .rule, .ruleWhenFits, .skill: false
        case .role, .roleDone, .messageCommand, .toolCheck, .finishCheck, .rawHook, .plugin: true
        }
    }

    /// The folder the link `url` leads to; `nil` when it is no link.
    private static func target(ofLink url: URL) -> URL? {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: PathKey.plain(url)) else {
            return nil
        }
        return URL(filePath: destination, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
    }

    // MARK: - Files

    /// A role had a list of tools when it could only read: no Bash and no edits.
    private static let readOnlyTools = "Read, Grep, Glob, WebFetch, WebSearch"

    private static func subagent(_ role: OldRole, named name: String) -> String {
        let model = role.model == .sameAsMain ? "inherit" : role.model.rawValue
        var fields = [("name", name), ("description", role.callItFor), ("model", model)]
        if role.access == .readOnly { fields.append(("tools", readOnlyTools)) }
        return markdown(fields, role.instructions)
    }

    private static func markdown(_ fields: [(String, String)], _ body: String) -> String {
        let header = fields.map { key, value in
            "\(key): \(key == "description" ? JSONText.quoted(Frontmatter.oneLine(value)) : value)\n"
        }
        return "---\n" + header.joined() + "---\n" + (body.isEmpty ? "" : "\n\(body)\n")
    }

    /// The places given to lines so far.
    private struct Places {
        let reserved: [String]
        var agentsOwnSets: Set<String> = []
        private var taken: Set<String> = []

        init(reserved: [String]) {
            self.reserved = reserved
        }

        /// `place`, its name with a number when another line has it.
        mutating func take(_ place: FlowPlace) -> FlowPlace {
            var free = place
            free.name = NumberedName.free(place.name) { name in
                var tried = place
                tried.name = name
                return taken.contains(tried.path)
            }
            taken.insert(free.path)
            return free
        }
    }
}
