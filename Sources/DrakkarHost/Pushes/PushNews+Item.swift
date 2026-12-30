import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension PushDesk.Item {
    init(_ ask: PendingAsk, date: Timestamp, at now: ContinuousClock.Instant) {
        self.init(
            key: PushNews.key(ofAsk: ask.id),
            source: .ask(ask),
            category: .needsMe,
            waits: true,
            at: date,
            came: now
        )
    }

    init(_ setup: SetupOfWorkspace, date: Timestamp, at now: ContinuousClock.Instant) {
        self.init(
            key: PushNews.key(ofSetup: setup.id),
            source: .setup(setup),
            category: .needsMe,
            waits: true,
            at: date,
            came: now
        )
    }

    init?(_ notice: HostNotice, of role: HostEngine.Role, date: Timestamp, at now: ContinuousClock.Instant?) {
        let (category, waits): (PushDesk.Category, Bool)
        switch notice.kind {
        case .needsYou: (category, waits) = (.needsMe, true)
        case .failed, .limit: (category, waits) = (.needsMe, false)
        // The Mac's own window tells of a sign-in lost there.
        case .machine where notice.trouble == .agentLogin && role == .server: (category, waits) = (.needsMe, true)
        case .done: (category, waits) = (.done, false)
        case .automation: (category, waits) = (.automation, false)
        default: return nil
        }
        self.init(
            key: notice.subject,
            source: .notice(notice),
            category: category,
            waits: waits,
            at: now == nil ? notice.at : date,
            came: now
        )
    }

    var notice: HostNotice? { if case .notice(let notice) = source { notice } else { nil } }

    var agentID: String? {
        switch source {
        case .ask(let ask): ask.seat.pane
        case .notice(let notice): notice.agentID
        case .setup: nil
        }
    }
}

extension PushNews {
    init(_ item: PushDesk.Item, placeName: String?, limitReset: String?) {
        switch item.source {
        case .ask(let ask): self.init(ask, key: item.key, place: placeName)
        case .setup(let setup):
            self.init(key: item.key, kind: .setup, place: placeName, target: .setup(setup.address))
        case .notice(let notice): self.init(notice, place: placeName, limitReset: limitReset)
        }
    }

    private init(_ ask: PendingAsk, key: String, place: String?) {
        let detail = ask.content.pushed
        var purpose: String?
        if case .permission(let permission) = ask.content { purpose = permission.purpose }
        self.init(
            key: key,
            kind: .ask,
            place: place,
            agent: ask.agent,
            headline: ask.title,
            purpose: purpose,
            detail: detail?.text,
            lines: detail?.lineCount ?? 0,
            isWhole: ask.content.isPushedWhole && !ask.isCut,
            ask: Ask(id: ask.id, offers: ask.shownOffers, subject: ask.content.pushSubject),
            target: .agent(ask.seat.pane)
        )
    }

    private init(_ notice: HostNotice, place: String?, limitReset: String?) {
        let body = notice.kind == .failed ? notice.body.flatMap(AgentTurnWords.failureReason) : notice.body
        let detail = body ?? notice.ask.map(Self.text)
        let target: Target? =
            if let item = notice.inboxItem { .inbox(item) } else if let id = notice.agentID { .agent(id) } else {
                notice.trouble == nil ? nil : .machine
            }
        self.init(
            key: notice.subject,
            kind: notice.trouble == nil ? Kind(rawValue: notice.kind.rawValue) : .signIn,
            place: notice.title ?? place,
            agent: notice.agent,
            headline: notice.kind == .limit ? AgentTurnWords.usageLimit(limitReset) : nil,
            detail: detail,
            lines: detail.map { PendingAsk.Text($0).lineCount } ?? 0,
            isWhole: (detail?.count ?? 0) < HostNotice.bodyLimit,
            target: target
        )
    }

    private static func text(of ask: AgentAsk.Draft) -> String {
        switch ask.subject {
        case .text(let text), .command(let text): text
        case .path(let path): URL(filePath: path).lastPathComponent
        }
    }
}

extension PendingAsk.Content {
    fileprivate var pushSubject: PushNews.Ask.Subject {
        switch self {
        case .permission(let permission):
            switch permission.subject {
            case .command: .command
            case .text: .text
            case .edits: .edits
            case .unknown(let kind): PushNews.Ask.Subject(rawValue: kind)
            }
        case .questions: .questions
        case .plan: .plan
        case .unknown(let kind): PushNews.Ask.Subject(rawValue: kind)
        }
    }

    fileprivate var pushed: PendingAsk.Text? {
        switch self {
        case .permission(let permission):
            switch permission.subject {
            case .command(let text), .text(let text): text
            case .edits(let edits):
                PendingAsk.Text(edits.files.map { URL(filePath: $0.path).lastPathComponent }.joined(separator: "\n"))
            case .unknown: nil
            }
        case .questions(let questions): PendingAsk.Text(questions.map(\.text).joined(separator: "\n"))
        case .plan(let plan): plan
        case .unknown: nil
        }
    }

    fileprivate var isPushedWhole: Bool {
        switch self {
        case .permission(let permission):
            switch permission.subject {
            case .command, .text: true
            case .edits, .unknown: false
            }
        case .questions(let questions): questions.allSatisfy(\.options.isEmpty)
        case .plan: true
        case .unknown: false
        }
    }
}
