import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs Claude Code, whose sessions live in `folders`.
package struct ClaudeHostAdapter: HostAgentAdapter {
    /// Claude Code's folder on the machine: its session registry, transcripts and the folders it writes in.
    package let folders: ClaudeFolders

    package init(folders: ClaudeFolders) {
        self.folders = folders
    }

    package var kind: AgentKind { .claude }
    package var profile: AgentProfile { ClaudeAgent.profile }
    package var capabilities: AgentCapabilities { ClaudeAgent.capabilities }
    package var hookReader: any AgentHookReader.Type { ClaudeHookReader.self }
    package var flowDialect: (any FlowDialect)? { ClaudeFlowDialect() }
    package var timings: AgentTimings { .claude }
    package var alwaysWritable: [URL] { EditGuard.writable(in: folders) }

    package func copyProbe(on platform: any HostPlatform) -> any AgentCopyProbe {
        ClaudeCopyProbe(home: folders, processStart: { platform.processStart(of: $0) })
    }
}

extension HostAgentAdapters {
    /// Claude Code's folders, whose sessions and transcripts the engine reads.
    ///
    /// - Precondition: The adapter of ``AgentKind/claude`` is a ``ClaudeHostAdapter``.
    var claudeFolders: ClaudeFolders {
        guard let claude = self[.claude] as? ClaudeHostAdapter else {
            preconditionFailure("The engine reads sessions through Claude Code's own adapter")
        }
        return claude.folders
    }
}
