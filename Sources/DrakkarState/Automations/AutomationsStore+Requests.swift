import DrakkarModel
import Foundation

extension AutomationsStore: AgentRequestPlace {
    func waits(_ id: UUID, about automation: UUID) -> Bool { row(asked: id) != nil }

    func allow(_ id: UUID, about automation: UUID) async throws {
        guard let (entry, asked) = row(asked: id) else { throw AgentRequestGone() }
        try await allow(asked, of: entry)
    }

    func decline(_ id: UUID, about automation: UUID) async throws {
        guard let (entry, asked) = row(asked: id) else { throw AgentRequestGone() }
        try await decline(asked, of: entry)
    }

    private func row(asked id: UUID) -> (AutomationEntry, AutomationAsked)? {
        for entry in entries {
            if let asked = entry.asked, asked.id == id { return (entry, asked) }
        }
        return nil
    }

    package func allow(_ asked: AutomationAsked, of entry: AutomationEntry) async throws {
        let home = try home(ofRow: entry.slug)
        try await answering(home) { () async throws(AutomationStoreError) in
            let allowed = try await home.store.allowRequest(asked.id, in: home.slug, shown: entry.hash ?? "")
            await noteUsersOwn(allowed, in: home)
        }
    }

    package func decline(_ asked: AutomationAsked, of entry: AutomationEntry) async throws {
        let home = try home(ofRow: entry.slug)
        let deletion = try await answering(home) { () async throws(AutomationStoreError) in
            try await home.store.declineRequest(asked.id, in: home.slug)
        }
        if let deletion { tellDeleted(deletion, ofRow: entry.slug, in: home) }
    }

    private func answering<Value>(
        _ home: AutomationHome,
        _ answer: () async throws(AutomationStoreError) -> Value
    ) async throws -> Value {
        do throws(AutomationStoreError) {
            let value = try await answer()
            await reread(home)
            return value
        } catch {
            await reread(home)
            if case .changedSince = error { throw AgentRequestGone() }
            throw AutomationActionError.refused(reason: ErrorText.of(error))
        }
    }

    func followRenames(_ renames: [ConnectionRename], inRequestOf slug: String) async throws(AutomationActionError) {
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            try await home.store.followRenames(renames, in: home.slug)
        } catch {
            throw .refused(reason: ErrorText.of(error))
        }
        await reread(home)
    }

    package static func requestText(_ asked: AutomationAsked) -> AgentRequestText {
        AgentRequestText(asked.isNew ? .add : .change, "automation")
    }
}
