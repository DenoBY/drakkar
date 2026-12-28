extension PendingAsk {
    package struct ListLimits: Hashable, Sendable {
        package private(set) var lines = ToolOutput.maxLines
        package private(set) var characters = ToolOutput.maxCharacters

        package init() {}

        package var halved: ListLimits? {
            guard lines > 1 else { return nil }
            var half = self
            half.lines /= 2
            half.characters /= 2
            return half
        }
    }

    /// The ask as a list carries it, ``isCut`` when that is not all of it.
    ///
    /// Everything in it shares the limits, not each text of its own: an ask of any number of files and options fits an
    /// RPC frame.
    package func listed(within limits: ListLimits = ListLimits()) -> PendingAsk {
        var room = Room(lines: limits.lines, scalars: limits.characters)
        var ask = self
        switch content {
        case .permission(var permission):
            permission.tool = room.take(permission.tool)
            permission.purpose = permission.purpose.map { room.take($0) }
            permission.suggestions = room.take(permission.suggestions) { $0.title = $1.take($0.title) }
            permission.subject = permission.subject.listed(in: &room)
            ask.content = .permission(permission)
        case .questions(let questions):
            ask.content = .questions(
                room.take(questions) { question, room in
                    question.header = question.header.map { room.take($0) }
                    question.text = room.take(question.text)
                    question.options = room.take(question.options) { option, room in
                        option.title = room.take(option.title)
                        option.explanation = option.explanation.map { room.take($0) }
                    }
                }
            )
        case .plan(var plan):
            plan.text = room.take(plan.text)
            ask.content = .plan(plan)
        case .unknown:
            break
        }
        ask.isCut = isCut || room.leftSomethingOut
        return ask
    }

    fileprivate struct Room {
        var lines: Int
        /// Scalars, not characters: one character may be of any length.
        var scalars: Int
        var leftSomethingOut = false

        mutating func take(_ text: String) -> String {
            let all = text.unicodeScalars
            var end = all.startIndex
            while end < all.endIndex, lines > 0, scalars > 0 {
                scalars -= 1
                if all[end] == "\n" { lines -= 1 }
                end = all.index(after: end)
            }
            lines = max(0, lines - 1)
            if end < all.endIndex { leftSomethingOut = true }
            return String(all[..<end])
        }

        mutating func take<Item>(_ items: [Item], _ cut: (inout Item, inout Room) -> Void) -> [Item] {
            var taken: [Item] = []
            for var item in items {
                guard lines > 0, scalars > 0 else {
                    leftSomethingOut = true
                    break
                }
                cut(&item, &self)
                taken.append(item)
            }
            return taken
        }
    }
}

extension PendingAsk.Subject {
    fileprivate func listed(in room: inout PendingAsk.Room) -> PendingAsk.Subject {
        switch self {
        case .command(var command):
            command.text = room.take(command.text)
            return .command(command)
        case .text(var text):
            text.text = room.take(text.text)
            return .text(text)
        case .edits(var edits):
            edits.files = room.take(edits.files) { file, room in
                file.path = room.take(file.path)
                file.hunks = room.take(file.hunks) { hunk, room in
                    hunk.header = room.take(hunk.header)
                    hunk.lines = room.take(hunk.lines) { $0.text = $1.take($0.text) }
                }
            }
            return .edits(edits)
        case .unknown:
            return self
        }
    }
}
