import Foundation

/// Transcript fixtures shaped like Claude Code 2.1 `.jsonl` files, with made-up content.
enum TranscriptFixtures {
    /// A short session with a dead branch, a rejected call and an interruption.
    ///
    /// It has a prompt, an exploration, an edit, a failing test run, an abandoned prompt left as a
    /// dead branch and a retry with a rejected MCP call. It also has records without a uuid, a
    /// broken line and a record type Drakkar does not know.
    static let session = #"""
        {"type":"permission-mode","permissionMode":"default","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11"}
        {"parentUuid":null,"isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":"Fix the failing test in sundial/core.py"},"uuid":"u1","timestamp":"2026-10-12T14:02:00.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"u1","isSidechain":false,"attachment":{"type":"skill_listing","content":"…"},"type":"attachment","uuid":"at1","timestamp":"2026-10-12T14:02:00.100Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"at1","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_1","type":"message","role":"assistant","content":[{"type":"thinking","thinking":"","signature":"c2ln"}]},"requestId":"req_1","type":"assistant","uuid":"a1","timestamp":"2026-10-12T14:02:03.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a1","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_1","type":"message","role":"assistant","content":[{"type":"text","text":"Let me find the test first."}]},"type":"assistant","uuid":"a2","timestamp":"2026-10-12T14:02:04.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a2","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_1","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_grep","name":"Grep","input":{"pattern":"def solar_noon","path":"/Users/dev/Projects/sundial","output_mode":"content"}}]},"type":"assistant","uuid":"a3","timestamp":"2026-10-12T14:02:05.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a3","isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_grep","type":"tool_result","content":"sundial/core.py:36:def solar_noon(longitude: float) -> float:"}]},"uuid":"u2","timestamp":"2026-10-12T14:02:05.500Z","toolUseResult":{"mode":"content","numFiles":0,"filenames":[],"content":"sundial/core.py:36:def solar_noon(longitude: float) -> float:","numLines":1},"sourceToolAssistantUUID":"a3","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"u2","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_2","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_read","name":"Read","input":{"file_path":"/Users/dev/Projects/sundial/sundial/core.py"}}]},"type":"assistant","uuid":"a4","timestamp":"2026-10-12T14:02:06.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a4","isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_read","type":"tool_result","content":"1\timport math\n2\t\n3\tdef solar_noon(longitude):\n4\t    return 720 - 4 * longitude"}]},"uuid":"u3","timestamp":"2026-10-12T14:02:06.400Z","toolUseResult":{"type":"text","file":{"filePath":"/Users/dev/Projects/sundial/sundial/core.py","content":"import math\n…","numLines":42,"startLine":1,"totalLines":42}},"sourceToolAssistantUUID":"a4","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"u3","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_3","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_edit","name":"Edit","input":{"file_path":"/Users/dev/Projects/sundial/sundial/core.py","old_string":"def solar_noon(longitude):","new_string":"def solar_noon(longitude: float) -> float:","replace_all":false}}]},"type":"assistant","uuid":"a5","timestamp":"2026-10-12T14:02:09.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a5","isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_edit","type":"tool_result","content":"The file /Users/dev/Projects/sundial/sundial/core.py has been updated successfully."}]},"uuid":"u4","timestamp":"2026-10-12T14:02:09.300Z","toolUseResult":{"filePath":"/Users/dev/Projects/sundial/sundial/core.py","oldString":"def solar_noon(longitude):","newString":"def solar_noon(longitude: float) -> float:","originalFile":"import math\n\ndef solar_noon(longitude):\n    return 720 - 4 * longitude\n","structuredPatch":[{"oldStart":2,"oldLines":3,"newStart":2,"newLines":3,"lines":[" ","-def solar_noon(longitude):","+def solar_noon(longitude: float) -> float:","     return 720 - 4 * longitude"]}],"userModified":false,"replaceAll":false},"sourceToolAssistantUUID":"a5","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"u4","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_4","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_test","name":"Bash","input":{"command":"python -m pytest tests/test_core.py -q","description":"Run the core tests"}}]},"type":"assistant","uuid":"a6","timestamp":"2026-10-12T14:02:12.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a6","isSidechain":false,"promptId":"p-1","type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"Exit code 1\n\u001b[31mFAILED\u001b[0m tests/test_core.py::test_noon\n1 failed, 4 passed in 0.52s","is_error":true,"tool_use_id":"toolu_test"}]},"uuid":"u5","timestamp":"2026-10-12T14:02:14.000Z","toolUseResult":"Error: Exit code 1","sourceToolAssistantUUID":"a6","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"u5","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_5","type":"message","role":"assistant","content":[{"type":"text","text":"One test still fails: `test_noon` expects a float."}]},"type":"assistant","uuid":"a7","timestamp":"2026-10-12T14:02:20.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a7","isSidechain":false,"promptId":"p-2","type":"user","message":{"role":"user","content":"Abandoned prompt that was edited"},"uuid":"x1","timestamp":"2026-10-12T14:03:00.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"x1","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_6","type":"message","role":"assistant","content":[{"type":"text","text":"Answer on the dead branch."}]},"type":"assistant","uuid":"x2","timestamp":"2026-10-12T14:03:02.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"main"}
        {"parentUuid":"a7","isSidechain":false,"promptId":"p-3","type":"user","message":{"role":"user","content":"File an issue for it"},"uuid":"u6","timestamp":"2026-10-12T14:04:00.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"fix-noon"}
        {"parentUuid":"u6","isSidechain":false,"message":{"model":"claude-opus-5-5","id":"msg_7","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_mcp","name":"mcp__github__create_issue","input":{"repo":"dev/sundial","title":"test_noon expects a float"}}]},"type":"assistant","uuid":"a8","timestamp":"2026-10-12T14:04:03.000Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"fix-noon"}
        {"parentUuid":"a8","isSidechain":false,"promptId":"p-3","type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed.","is_error":true,"tool_use_id":"toolu_mcp"}]},"uuid":"u7","timestamp":"2026-10-12T14:04:10.000Z","toolUseResult":"User rejected tool use","toolDenialKind":"user-rejected","sourceToolAssistantUUID":"a8","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"fix-noon"}
        {"parentUuid":"u7","isSidechain":false,"promptId":"p-3","type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]},"uuid":"u8","timestamp":"2026-10-12T14:04:10.010Z","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"fix-noon"}
        {"type":"ai-title","aiTitle":"Fix solar noon test","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11"}
        {not json at all
        {"type":"frame-link","frame":{"id":"f1"},"sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11"}
        {"parentUuid":"u8","isSidechain":false,"type":"system","subtype":"turn_duration","durationMs":130000,"messageCount":17,"timestamp":"2026-10-12T14:04:11.000Z","uuid":"s1","userType":"external","entrypoint":"cli","cwd":"/Users/dev/Projects/sundial","sessionId":"5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11","version":"2.1.296","gitBranch":"fix-noon"}

        """#

    static var sessionData: Data {
        Data(session.utf8)
    }

    // MARK: - Builders for focused tests

    /// A JSONL line from a record, as Claude Code writes it: compact JSON.
    static func line(_ record: [String: Any]) -> String {
        // The records are literals made of JSON types, so serialization cannot fail.
        let data = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    /// A JSONL file from records, chained by `parentUuid` in the given order unless a record sets one.
    static func jsonl(_ records: [[String: Any]]) -> Data {
        var previous: String?
        var lines: [String] = []
        for var record in records {
            if record["uuid"] != nil, record["parentUuid"] == nil {
                record["parentUuid"] = previous ?? NSNull()
            }
            if let uuid = record["uuid"] as? String {
                previous = uuid
            }
            lines.append(line(record))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func user(_ uuid: String, _ content: Any, extra: [String: Any] = [:]) -> [String: Any] {
        base(uuid, type: "user", extra: extra).merging(["message": ["role": "user", "content": content]]) { $1 }
    }

    static func assistant(_ uuid: String, _ blocks: [[String: Any]], extra: [String: Any] = [:]) -> [String: Any] {
        base(uuid, type: "assistant", extra: extra)
            .merging(["message": ["role": "assistant", "type": "message", "content": blocks]]) { $1 }
    }

    static func toolUse(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    static func toolResult(_ id: String, _ content: Any, isError: Bool = false) -> [String: Any] {
        ["type": "tool_result", "tool_use_id": id, "content": content, "is_error": isError]
    }

    static func result(
        _ uuid: String,
        _ id: String,
        _ content: Any,
        isError: Bool = false,
        toolUseResult: Any? = nil
    ) -> [String: Any] {
        var extra: [String: Any] = [:]
        if let toolUseResult {
            extra["toolUseResult"] = toolUseResult
        }
        return user(uuid, [toolResult(id, content, isError: isError)], extra: extra)
    }

    static func text(_ text: String) -> [String: Any] {
        ["type": "text", "text": text]
    }

    static func attachment(_ uuid: String, _ attachment: [String: Any]) -> [String: Any] {
        base(uuid, type: "attachment", extra: ["attachment": attachment])
    }

    private static func base(_ uuid: String, type: String, extra: [String: Any]) -> [String: Any] {
        let record: [String: Any] = [
            "type": type,
            "uuid": uuid,
            "isSidechain": false,
            "timestamp": "2026-10-12T14:00:00.000Z",
            "cwd": "/Users/dev/Projects/sundial",
            "sessionId": "5f0c2a8e-1b7d-4c3e-9a61-0d2f4e8b7c11",
            "gitBranch": "main",
            "entrypoint": "cli",
            "version": "2.1.296",
        ]
        return record.merging(extra) { $1 }
    }
}
