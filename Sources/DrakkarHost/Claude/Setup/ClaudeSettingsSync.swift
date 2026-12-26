import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Takes the Mac's `settings.json` of Claude Code into the agents' own on a server.
///
/// A key the Mac never carried stays as the server has it. One sync at a time.
package actor ClaudeSettingsSync {
    private let folders: ClaudeSetupFolders

    package init(folders: ClaudeSetupFolders) {
        self.folders = folders
    }

    var carriedSettings: VersionedFile<[String]> {
        folders.agent.stored(folders.carriedSettings, versions: CarriedSettingsVersions.self)
    }

    private enum CarriedSettingsVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// Takes what of the Mac's `settings.json` a server takes into the agents' own.
    ///
    /// - Parameter mac: The Mac's file, a JSON object.
    /// - Returns: What was taken and what was skipped.
    /// - Throws: `AgentSetupFailure.diskFailed` when the file cannot be written; `programFailed` when the agents'
    ///   file is not a JSON object, which is left as it is.
    package func sync(_ mac: JSONValue) throws(AgentSetupFailure) -> AgentSettingsSyncResult {
        let carried = ClaudeSettingsTransfer.carried(from: mac.objectValue ?? [:])
        let server: [String: JSONValue]
        do {
            server = try settings()
        } catch {
            throw .programFailed("The settings.json of the agents does not read as JSON.")
        }
        let before = Set(try carriedSettings.forSync() ?? [])
        let merged = ClaudeSettingsTransfer.merged(server, carrying: carried.settings, carriedBefore: before)
        do {
            try writeAgentsSettings(merged)
            try carriedSettings.write(Set(carried.settings.keys).sorted())
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        return AgentSettingsSyncResult(skipped: carried.skipped)
    }

    /// The agents' `settings.json`, empty when there is none.
    ///
    /// - Throws: When it is there and not a JSON object.
    package nonisolated func settings() throws -> [String: JSONValue] {
        guard let data = try StoredFile.read(folders.settings) else { return [:] }
        guard case .object(let object) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw StoredFile.Failure(reason: "not a JSON object")
        }
        return object
    }

    /// Replaces the agents' `settings.json`, Claude Code's own format, which is not versioned: indented, keys sorted.
    private func writeAgentsSettings(_ settings: [String: JSONValue]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(JSONValue.object(settings))
        try StoredFile.write(data, to: folders.settings)
    }
}
