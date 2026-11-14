import Foundation

/// Output of real runs of `claude -p --output-format stream-json`, as Drakkar recorded it.
package enum ClaudeStreamSamples {
    /// The session of ``blockedNetwork``.
    package static let blockedSession = "b383fcb0-b571-4aaf-beb0-9c2ae691d12b"

    /// The text of the API error of ``blockedNetwork``.
    package static let blockedText =
        "API Error: Request blocked before it reached Anthropic's API (HTTP 403) · the network this request came "
        + "from isn't allowed: usually an unsupported region, or a VPN, proxy or hosting network · signing in "
        + "again won't change this · check your VPN or network and retry · supported regions: "
        + "https://anthropic.com/supported-countries"

    /// A run that the network in front of Anthropic's API refused, a line of Run first before the agent's lines.
    ///
    /// The `init` line is cut down to its fields that matter; the others are whole.
    package static let blockedNetwork = [
        "Collect file: /tmp/automations/check/data/collect-2026-11-06-1242.md",
        """
        {"type":"system","subtype":"init","cwd":"/tmp/automations/check","session_id":"\(blockedSession)",\
        "tools":["Edit","Glob","Grep","Read","Skill","Write","mcp__drakkar__inbox_ask","mcp__drakkar__inbox_report"],\
        "mcp_servers":[{"name":"drakkar","status":"connected","source":"dynamic"}],"model":"claude-opus-5-5",\
        "permissionMode":"dontAsk","apiKeySource":"none","claude_code_version":"2.1.319","output_style":"default"}
        """,
        """
        {"type":"assistant","message":{"diagnostics":null,"id":"86d1ae5b-6c30-44a5-9046-c2d57aa60967",\
        "container":null,"model":"<synthetic>","role":"assistant","stop_details":null,"stop_reason":"stop_sequence",\
        "stop_sequence":"","type":"message","usage":{"output_tokens_details":null,"input_tokens":0,\
        "output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,\
        "server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":null,\
        "cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":null,\
        "iterations":null,"speed":null,"fallback_credit":null},"content":[{"type":"text","text":"\(blockedText)"}],\
        "context_management":null},"parent_tool_use_id":null,"session_id":"\(blockedSession)",\
        "uuid":"59a8e9e9-adea-4d5a-a54a-0fa47a6906d8","timestamp":"2026-11-06T09:42:58.032Z",\
        "error":"invalid_request","is_api_error_message":true,"api_error_status":403,\
        "api_error":"network_edge_blocked","api_error_origin":"first_party"}
        """,
        """
        {"duration_api_ms":0,"stop_reason":"stop_sequence","session_id":"\(blockedSession)","total_cost_usd":0,\
        "usage":{"output_tokens_details":{"thinking_tokens":0},"input_tokens":0,"cache_creation_input_tokens":0,\
        "cache_read_input_tokens":0,"output_tokens":0,"server_tool_use":{"web_search_requests":0,\
        "web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":0,\
        "ephemeral_5m_input_tokens":0},"inference_geo":"","iterations":[],"speed":"standard",\
        "fallback_credit":null},"modelUsage":{},"permission_denials":[],"terminal_reason":"api_error",\
        "fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,\
        "requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,\
        "spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},\
        "refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,\
        "is_error":true,"num_turns":1,"subtype":"success","api_error_status":403,"api_error_origin":"first_party",\
        "api_error":"network_edge_blocked","result":"\(blockedText)","type":"result","duration_ms":363,\
        "uuid":"9462b0e5-ec08-42c4-855f-3cffaf632f65","queued_turn_count":0,"result_index":0,\
        "model_usage_since_last_result":{},"credential_expires_at":"2026-12-01T22:09:03.385Z"}
        """,
    ]

    /// ``blockedNetwork`` with `api_error` replaced by `code`, on both lines that carry it.
    package static func failure(code: String) -> [String] {
        blockedNetwork.map {
            $0.replacingOccurrences(of: #""api_error":"network_edge_blocked""#, with: #""api_error":"\#(code)""#)
        }
    }
}
