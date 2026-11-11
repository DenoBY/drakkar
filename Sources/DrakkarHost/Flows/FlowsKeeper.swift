import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The host's copy of the Mac's flows and the changes its agents asked for, which wait for a client of the Mac, and
/// the Mac's settings its agents' tools go by (`agent.settings`).
///
/// A server keeps them in its data folder, 0600, so its checks, plugins, Always rules and agents' tools go on from what
/// the Mac last sent after the daemon restarts, and no proposal is lost:
///
/// - `flows-copy.json`: `{"version": 1, "copy": FlowsCopy}`;
/// - `flow-proposals.json`: `{"version": 1, "proposals": [FlowProposal]}`, oldest first;
/// - `mac-settings.json`: `{"version": 1, "settings": MacAgentSettings}`.
///
/// A file from a newer Drakkar is neither read nor written over; one that cannot be read is set aside. This Mac's host
/// keeps them in memory: the Mac sends its flows again each launch, takes its agents' proposals at once, and its window
/// answers its own agents' tools.
struct FlowsKeeper {
    /// Version of the files' layout.
    static let currentVersion = 1
    static let copyFileName = "flows-copy.json"
    static let proposalsFileName = "flow-proposals.json"
    static let settingsFileName = "mac-settings.json"
    /// The most proposals kept: an agent that asks again and again with no Mac to take them does not grow the file
    /// for ever; the oldest go first.
    static let proposalLimit = 256

    /// The last copy a client sent, `nil` before any.
    private(set) var copy: FlowsCopy?
    /// The proposals no client took yet, oldest first.
    private(set) var proposals: [FlowProposal] = []
    /// The last settings a client told, `nil` before any.
    private(set) var macSettings: MacAgentSettings?

    private let folder: URL?
    private let log: any HostLog
    /// A file this run must not write over: unreadable and not set aside, or from a newer Drakkar.
    private var keptAsIs: Set<String> = []

    /// Reads what `folder` keeps; `nil` keeps everything in memory.
    init(folder: URL?, log: any HostLog) {
        self.folder = folder
        self.log = log
        copy = read(CopyFile.self, from: Self.copyFileName)?.copy
        proposals = read(ProposalsFile.self, from: Self.proposalsFileName)?.proposals ?? []
        macSettings = read(SettingsFile.self, from: Self.settingsFileName)?.settings
    }

    /// Keeps `settings` in place of the last ones.
    ///
    /// - Returns: True when they differ from those kept.
    mutating func keep(_ settings: MacAgentSettings) -> Bool {
        guard settings != macSettings else { return false }
        macSettings = settings
        write(SettingsFile(settings: settings), to: Self.settingsFileName)
        return true
    }

    /// Keeps `copy` in place of the last one.
    mutating func keep(_ copy: FlowsCopy) {
        guard copy != self.copy else { return }
        self.copy = copy
        write(CopyFile(copy: copy), to: Self.copyFileName)
    }

    /// Keeps `proposal` after the others; the oldest go when there are more than ``proposalLimit``.
    ///
    /// - Returns: The proposals let go to keep within the limit.
    mutating func keep(_ proposal: FlowProposal) -> [FlowProposal] {
        proposals.append(proposal)
        let dropped = Array(proposals.prefix(max(0, proposals.count - Self.proposalLimit)))
        proposals.removeFirst(dropped.count)
        saveProposals()
        return dropped
    }

    /// Forgets the proposals with `ids`.
    ///
    /// - Returns: Those it kept.
    mutating func take(_ ids: Set<UUID>) -> [FlowProposal] {
        let taken = proposals.filter { ids.contains($0.id) }
        guard !taken.isEmpty else { return [] }
        proposals.removeAll { ids.contains($0.id) }
        saveProposals()
        return taken
    }

    private mutating func saveProposals() {
        write(ProposalsFile(proposals: proposals), to: Self.proposalsFileName)
    }

    // MARK: - Files

    private struct CopyFile: Codable {
        var version = FlowsKeeper.currentVersion
        var copy: FlowsCopy
    }

    private struct ProposalsFile: Codable {
        var version = FlowsKeeper.currentVersion
        var proposals: [FlowProposal]
    }

    private struct SettingsFile: Codable {
        var version = FlowsKeeper.currentVersion
        var settings: MacAgentSettings
    }

    /// The contents of the file `name`, `nil` when there is none or it cannot be read.
    private mutating func read<Content: Decodable>(_ type: Content.Type, from name: String) -> Content? {
        guard let file = folder?.appending(path: name, directoryHint: .notDirectory) else { return nil }
        let data: Data
        do {
            guard let read = try StoredFile.read(file) else { return nil }
            data = read
        } catch {
            log.error("\(name) not read", detail: error.reason)
            keptAsIs.insert(name)
            return nil
        }
        // Reading a newer layout could drop what this version does not know, and the next write would erase it.
        if let version = StoredFile.version(of: data), version > Self.currentVersion {
            log.error("\(name) comes from a newer Drakkar (version \(version)); left as it is")
            keptAsIs.insert(name)
            return nil
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            log.error("\(name) is broken; set aside")
            if !StoredFile.setAside(file) { keptAsIs.insert(name) }
            return nil
        }
        return content
    }

    private func write(_ content: some Encodable, to name: String) {
        guard let file = folder?.appending(path: name, directoryHint: .notDirectory), !keptAsIs.contains(name) else {
            return
        }
        do throws(StoredFile.Failure) {
            guard let data = try? StoredFile.encode(content) else { return log.error("\(name) not written: no JSON") }
            try StoredFile.write(data, to: file)
        } catch {
            log.error("\(name) not written", detail: error.reason)
        }
    }
}
