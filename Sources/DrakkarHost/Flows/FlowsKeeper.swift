import DrakkarLocalFiles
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
/// - `flows-copy.json`: `{"version": 2, "copy": FlowsCopy}`;
/// - `flow-proposals.json`: `{"version": 2, "proposals": [FlowProposal]}`, oldest first;
/// - `mac-settings.json`: `{"version": 1, "settings": MacAgentSettings}`.
///
/// A file from a newer Drakkar is neither read nor written over; one that cannot be read is set aside. This Mac's host
/// keeps them in memory: the Mac sends its flows again each launch, takes its agents' proposals at once, and its window
/// answers its own agents' tools.
struct FlowsKeeper {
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

    private var files: StateFiles

    /// Reads what `folder` keeps; `nil` keeps everything in memory.
    init(folder: URL?, log: DrakkarLog) {
        files = StateFiles(folder: folder, log: log)
        copy = files.read(CopyFile.self, from: Self.copyFileName)?.copy
        proposals = files.read(ProposalsFile.self, from: Self.proposalsFileName)?.proposals ?? []
        macSettings = files.read(SettingsFile.self, from: Self.settingsFileName)?.settings
    }

    /// Keeps `settings` in place of the last ones.
    ///
    /// - Returns: True when they differ from those kept.
    mutating func keep(_ settings: MacAgentSettings) -> Bool {
        guard settings != macSettings else { return false }
        macSettings = settings
        files.write(SettingsFile(settings: settings), to: Self.settingsFileName)
        return true
    }

    /// Keeps `copy` in place of the last one.
    mutating func keep(_ copy: FlowsCopy) {
        guard copy != self.copy else { return }
        self.copy = copy
        files.write(CopyFile(copy: copy), to: Self.copyFileName)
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
        files.write(ProposalsFile(proposals: proposals), to: Self.proposalsFileName)
    }

    // MARK: - Files

    struct CopyFile: StateFileContent {
        var copy: FlowsCopy

        static let coding = VersionedFileCoding.readable.dates(.secondsSince2001)

        /// Version 1 held lines of the format before flows were folders of files: the Mac sends its flows as it connects,
        /// so it is not taken over.
        enum Versions: Int, DataFileVersions {
            case v2 = 2

            static let kind = DataFileKind.cache

            func upgraded(_ file: JSONValue) -> JSONValue? {
                switch self {
                case .v2: nil
                }
            }
        }
    }

    struct ProposalsFile: StateFileContent {
        var proposals: [FlowProposal]

        enum Versions: Int, DataFileVersions {
            case v1 = 1
            case v2

            static let kind = DataFileKind.userData

            func upgraded(_ file: JSONValue) -> JSONValue? {
                switch self {
                case .v1: Self.withoutLineChanges(file)
                case .v2: nil
                }
            }

            /// Changes of lines and sets of the format before flows were folders of files say nothing of today's: the Mac
            /// refuses them, saying why.
            private static func withoutLineChanges(_ file: JSONValue) -> JSONValue {
                guard var fields = file.objectValue, let proposals = fields["proposals"]?.arrayValue else {
                    return file
                }
                fields["proposals"] = .array(
                    proposals.map { proposal in
                        guard var fields = proposal.objectValue, let change = fields["change"]?.objectValue,
                            ["saveLine", "deleteLine", "saveSet"].contains(where: { change[$0] != nil })
                        else { return proposal }
                        fields["change"] = ["outdated": [:]]
                        return .object(fields)
                    }
                )
                return .object(fields)
            }
        }
    }

    struct SettingsFile: StateFileContent {
        var settings: MacAgentSettings

        static let coding = VersionedFileCoding.readable.dates(.secondsSince2001)

        enum Versions: Int, DataFileVersions {
            case v1 = 1

            static let kind = DataFileKind.cache

            func upgraded(_ file: JSONValue) -> JSONValue? {
                switch self {
                case .v1: nil
                }
            }
        }
    }
}
