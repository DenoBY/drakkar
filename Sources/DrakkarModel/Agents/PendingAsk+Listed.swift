extension PendingAsk {
    package typealias ListLimits = DrakkarModel.ListLimits

    /// The ask as a list carries it, ``isCut`` when that is not all of it.
    ///
    /// Everything in it shares the limits, not each text of its own: an ask of any number of files and options fits an
    /// RPC frame.
    package func listed(within limits: ListLimits = ListLimits()) -> PendingAsk {
        var room = ListRoom(within: limits)
        var ask = self
        switch content {
        case .permission(var permission):
            permission.tool = room.take(permission.tool)
            permission.purpose = permission.purpose.map { room.take($0) }
            permission.suggestions = room.take(permission.suggestions) { suggestion, room in
                suggestion.title = room.take(suggestion.title)
                suggestion.items = suggestion.items.map { room.take($0) { $0 = $1.take($0) } }
                suggestion.scope = suggestion.scope.map { room.take($0) }
            }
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
}

extension PendingAsk.Subject {
    fileprivate func listed(in room: inout ListRoom) -> PendingAsk.Subject {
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
