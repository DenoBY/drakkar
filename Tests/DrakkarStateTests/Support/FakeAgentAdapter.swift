import DrakkarModel
import DrakkarTestSupport
import Foundation

@testable import DrakkarServices

extension AgentUnderTest {
    func ownMacAdapters(
        writeFiles: @escaping @Sendable (HookEndpoint) throws -> Void = { _ in }
    ) -> [any AgentAdapter] {
        #if DEBUG
            kind == .fake ? [FakeAgentAdapter(writeFiles: writeFiles)] : []
        #else
            []
        #endif
    }
}

#if DEBUG
    struct FakeAgentAdapter: AgentAdapter {
        let agent: any AgentDefinition = FakeAgent()
        let locator: any AgentLocator = FakeAgentLocator()
        var writeFiles: @Sendable (HookEndpoint) throws -> Void = { _ in }

        func launcher(
            for endpoint: HookEndpoint,
            environment: [String: String],
            proxy: AgentProxy?
        ) throws -> any AgentLauncher {
            try writeFiles(endpoint)
            return FakeAgentLauncher(endpoint: endpoint)
        }
    }

    private struct FakeAgentLocator: AgentLocator {
        let lookupDescription = "on PATH"

        func locate(configuredPath: String?) async -> AgentLocation {
            .found(URL(filePath: configuredPath ?? "/bin/fake-agent"))
        }

        func forget() async {}
    }

    private struct FakeAgentLauncher: AgentLauncher {
        let endpoint: HookEndpoint

        func launch(
            _ start: AgentStart,
            program: URL,
            agentID: String,
            in place: AgentLaunchPlace
        ) throws(AgentLaunchError) -> AgentLaunch {
            let command = try FakeAgent().command(
                for: AgentCommandRequest(
                    session: start,
                    addedFolders: [],
                    profile: place.profile,
                    flowFolders: [],
                    files: AgentOwnValue(FakeLaunchFiles(hooks: "/fake-hooks.json")),
                    agentID: agentID,
                    hookURL: endpoint.url.absoluteString,
                    token: endpoint.token
                )
            )
            return AgentLaunch(
                executable: program,
                arguments: command.arguments,
                environment: command.environment,
                workingDirectory: place.directory,
                sessionID: start.runningSession,
                liveSourceAddress: command.liveSourceAddress
            )
        }
    }
#endif
