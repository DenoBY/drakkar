import DrakkarModel
import Foundation

extension ClaudeFolders {
    /// The user's instructions in the folder (`ClaudeInstructions`), which Drakkar syncs to the user's servers.
    package func instructionFiles() async throws -> [AgentInstructionFile] {
        try await AgentInstructionFiles.read(
            in: root,
            roots: ClaudeInstructions.roots,
            holds: ClaudeInstructions.holds
        )
    }

    /// Claude Code's user settings, `nil` without the file.
    ///
    /// - Throws: When the file is there and does not read, or not as JSON: its proxy may be what a server needs.
    @concurrent
    package func settings() async throws -> JSONValue? {
        let data: Data
        do {
            data = try Data(contentsOf: settingsFile)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// The bytes of Claude Code's user settings, `nil` without the file or when it does not read, which is logged.
    @concurrent
    package func settingsData() async -> Data? {
        do {
            return try Data(contentsOf: settingsFile)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            DrakkarLog(.agents).error("Claude Code's settings do not read", error: error)
            return nil
        }
    }
}
