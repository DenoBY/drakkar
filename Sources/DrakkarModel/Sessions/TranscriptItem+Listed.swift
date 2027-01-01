extension TranscriptItem {
    package func listed(within limits: ListLimits = ListLimits()) -> (item: TranscriptItem, isCut: Bool) {
        var room = ListRoom(within: limits)
        let item = listed(in: &room)
        return (item, room.leftSomethingOut)
    }

    private func listed(in room: inout ListRoom) -> TranscriptItem {
        switch self {
        case .prompt(let text, let date, let pastes):
            return .prompt(text: room.take(text), date: date, pastes: room.take(pastes) { $0 = $1.take($0) })
        case .toolCall(let call):
            return .toolCall(call.listed(in: &room))
        case .edit(let edit):
            return .edit(edit.listed(in: &room))
        case .task(var task):
            task.summary = room.take(task.summary)
            task.call = task.call.map { $0.listed(in: &room) }
            return .task(task)
        case .tasks(var change):
            change.tasks = room.take(change.tasks) { $0.subject = $1.take($0.subject) }
            return .tasks(change)
        case .answer, .attachment, .notice, .peerMessage, .recap, .interruption, .turnEnd:
            return listedText(in: &room)
        }
    }

    private func listedText(in room: inout ListRoom) -> TranscriptItem {
        switch self {
        case .answer(let markdown): .answer(markdown: room.take(markdown))
        case .attachment(let label, let path): .attachment(label: room.take(label), path: path.map { room.take($0) })
        case .notice(let text, let isError): .notice(text: room.take(text), isError: isError)
        case .peerMessage(let sender, let text): .peerMessage(sender: room.take(sender), text: room.take(text))
        case .recap(let text): .recap(room.take(text))
        case .interruption, .turnEnd, .prompt, .toolCall, .edit, .task, .tasks: self
        }
    }
}

extension ToolCall {
    fileprivate func listed(in room: inout ListRoom) -> ToolCall {
        var call = self
        call.displayName = room.take(displayName)
        call.purpose = purpose.map { room.take($0) }
        call.summary = summary.map { room.take($0) }
        call.subject = subject.map { room.take($0) }
        call.argument = room.take(argument)
        call.output = room.take(output)
        return call
    }
}

extension FileEdit {
    fileprivate func listed(in room: inout ListRoom) -> FileEdit {
        var edit = self
        edit.path = room.take(path)
        edit.hunks = room.take(hunks) { hunk, room in
            hunk.header = room.take(hunk.header)
            hunk.lines = room.take(hunk.lines) { $0.text = $1.take($0.text) }
        }
        return edit
    }
}
