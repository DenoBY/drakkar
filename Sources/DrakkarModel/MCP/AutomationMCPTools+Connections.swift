#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AutomationMCPTools {
    static func connectionDefinitions(inScratch: Bool, on machine: AutomationToolMachine) -> [MCPTool] {
        [
            connectionSaveDefinition(inScratch: inScratch, on: machine),
            connectionListDefinition(inScratch: inScratch),
            connectionDeleteDefinition(inScratch: inScratch),
            ConnectionCallTool.definition(),
        ]
    }

    private static func connectionSaveDefinition(inScratch: Bool, on machine: AutomationToolMachine) -> MCPTool {
        MCPTool(
            name: connectionSave,
            description: "Propose a connection: an MCP server, an SSH host or a named secret. It is only a "
                + "proposal, kept on \(machine.name): until the user clicks Allow in Settings › Connections, a new "
                + "connection does not work and one you change works as it was. A secret's value never goes "
                + "through you, the agent: write "
                + "${NAME} in its place and ask the user to set the value there; anything else in `env` or "
                + "`headers`, and what reads as a secret in `args` or `server.url`, is refused. A secret belongs "
                + "to its connection, so a ${NAME} here does not read a separate secret of that name. To rename "
                + "one, keep `name` and give `new_name`: its values, its Allow and the automations that use it "
                + "follow, and neither it nor `folder`, which moves it into a folder of the page, needs Allow; "
                + "another `name` makes a second connection. A connection in a folder is named <folder>.<name>, "
                + "as connection_list shows it, and so are its tools. Use only when the user asks you to connect "
                + "or rename something. Only the user binds a connection to projects, in Settings › Connections"
                + (inScratch
                    ? "."
                    : "; a new one you save is bound to your project, and you change only those bound to your "
                        + "project alone."),
            inputSchema: connectionSchema
        )
    }

    private static func connectionListDefinition(inScratch: Bool) -> MCPTool {
        MCPTool(
            name: connectionList,
            description: "List connections, in the order of the user's list in Settings › Connections: "
                + (inScratch
                    ? "every one" : "those the user bound to your project, directly or through their folder")
                + ", which you, the agent, call with \(connectionCall) or, for a plain secret, find in your "
                + "environment as $<env> from your start on"
                + (inScratch ? ", unless it would change how you sign in, work or reach the network" : "")
                + ". For each: name, kind, where it points, whether it "
                + "waits for the user's Allow (`change_waiting_for_allow`: your change of one that works), "
                + "the names of its secrets and whether each has a value, and `tools` "
                + "with the arguments each takes (`input_schema`), "
                + "or `tools_problem` when its server did not answer; `folder` is the folder it is in, if any, and "
                + "then its name is <folder>.<name>. An automation turns a tool on as `<connection>.<tool>`, such "
                + "as primrose.landing.exec for landing in the folder primrose. It shows no value, and neither "
                + "arguments nor headers, which can hold one.",
            inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]
        )
    }

    private static func connectionDeleteDefinition(inScratch: Bool) -> MCPTool {
        MCPTool(
            name: connectionDelete,
            description: "Delete a connection no automation uses once the user allows it; until then it works. One "
                + "that an automation uses is refused with their names: "
                + "the user deletes it in Settings › Connections."
                + (inScratch ? "" : " You delete only a connection bound to your project alone.")
                + " Use only when the user asks you to.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": [
                        "type": "string",
                        "description": "The connection's name, <folder>.<name> for one in a folder.",
                    ]
                ],
                "required": ["name"],
                "additionalProperties": false,
            ]
        )
    }

    private static let connectionSchema: JSONValue = [
        "type": "object",
        "properties": [
            "name": [
                "type": "string",
                "description": .string(
                    "Its name: letters, digits, - and _, the prefix of its tools; <folder>.<name> for one in a "
                        + "folder, unique within it. A plain secret's name within its folder is its env name. An "
                        + "existing name proposes a change to that connection."
                ),
            ],
            newNameKey: [
                "type": "string",
                "description": .string(
                    "Renames the existing connection `name` to this whole name: another folder in it moves the "
                        + "connection there. Other fields along with it propose a change to the renamed connection, "
                        + "which waits for Allow."
                ),
            ],
            "kind": [
                "type": "string",
                "enum": ["mcp", "ssh", "secret"],
                "description": "Needed unless the call only renames.",
            ],
            "server": [
                "type": "object",
                "description": .string(
                    "For mcp, as a server's README shows it, without the mcpServers wrapper: command, args, env; or "
                        + "url, headers. Values in env and headers are ${NAME}, as in \"Bearer ${TRACKER_KEY}\"."
                ),
            ],
            "host": ["type": "string", "description": "For ssh."],
            "port": ["type": "integer", "description": "For ssh; 22 by default."],
            "user": ["type": "string", "description": "For ssh."],
            "key_file": [
                "type": "string",
                "description": .string(
                    "For ssh: the private key's path on this Mac, such as ~/.ssh/deploy_ed25519. Without it the user "
                        + "pastes a key in Settings › Connections. You, the agent, never read the key."
                ),
            ],
            folderKey: [
                "type": "string",
                "description": .string(
                    "The folder of Settings › Connections to move it into, made when there is none of that name, "
                        + "which it takes into its name; an empty string takes it out of its folder. Without it the "
                        + "connection stays where it is."
                ),
            ],
        ],
        "required": ["name"],
        "additionalProperties": false,
    ]
}
