/// The input of the hooks of Codex CLI 0.180.0 with neutral paths.
///
/// The ones of a subagent, an MCP tool and a model request are put together by the shapes its runs logged; the others
/// are recorded whole.
package enum CodexHookSamples {
    /// The session of every sample.
    package static let session = "01a2afab-6772-7133-9368-21f24950978b"
    /// The subagent of the samples that have one: its thread's id.
    package static let subagent = "01a2a2c1-149b-7c60-b36b-a59785fd9735"

    package static let sessionStartStartup = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "SessionStart",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "source": "startup"
        }
        """#

    package static let sessionStartResume = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "SessionStart",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "source": "resume"
        }
        """#

    package static let sessionEnd = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "SessionEnd",
          "reason": "other"
        }
        """#

    package static let userPromptSubmit = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-6afe-72d0-852f-8112fab7f372",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "UserPromptSubmit",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "prompt": "What is the project codeword? Answer with it, and also run the command: cat notes.txt"
        }
        """#

    package static let preToolUseBash = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-77f1-7422-91d2-b8a9342994e0",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PreToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "Bash",
          "tool_input": {
            "command": "pwd && rg --files -g 'AGENTS.md' -g 'notes.txt' -g 'made.txt' -g '!node_modules' -g '!vendor'"
          },
          "tool_use_id": "exec-d4a19927-e51b-4d85-b393-57237c30dbb9"
        }
        """#

    package static let postToolUseBash = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-77f1-7422-91d2-b8a9342994e0",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PostToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "Bash",
          "tool_input": {
            "command": "pwd && rg --files -g 'AGENTS.md' -g 'notes.txt' -g 'made.txt' -g '!node_modules' -g '!vendor'"
          },
          "tool_response": "/tmp/project\nnotes.txt\n",
          "tool_use_id": "exec-d4a19927-e51b-4d85-b393-57237c30dbb9"
        }
        """#

    package static let preToolUsePatch = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-77f1-7422-91d2-b8a9342994e0",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PreToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "apply_patch",
          "tool_input": {
            "command": "*** Begin Patch\n*** Update File: /tmp/project/notes.txt\n@@\n alpha\n+beta\n*** End Patch"
          },
          "tool_use_id": "exec-9f3611ee-b887-4a5e-b0c1-d618db0e64dd",
          "tool_target_is_remote": false
        }
        """#

    package static let postToolUsePatch = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-77f1-7422-91d2-b8a9342994e0",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PostToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "apply_patch",
          "tool_input": {
            "command": "*** Begin Patch\n*** Update File: /tmp/project/notes.txt\n@@\n alpha\n+beta\n*** End Patch"
          },
          "tool_response": "Exit code: 0\nWall time: 0.1 seconds\nOutput:\nSuccess. Updated the following files:\nM /tmp/project/notes.txt\n",
          "tool_use_id": "exec-9f3611ee-b887-4a5e-b0c1-d618db0e64dd",
          "tool_target_is_remote": false
        }
        """#

    package static let permissionRequestBash = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afae-2527-7712-a279-d110d7669031",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PermissionRequest",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "Bash",
          "tool_input": {
            "command": "touch made.txt",
            "description": "Do you want to allow creating made.txt in this read-only workspace?",
            "sandbox_permissions": "require_escalated"
          }
        }
        """#

    package static let permissionRequestPatch = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-77f1-7422-91d2-b8a9342994e0",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PermissionRequest",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "apply_patch",
          "tool_input": {
            "command": "*** Begin Patch\n*** Update File: /tmp/project/notes.txt\n@@\n alpha\n+beta\n*** End Patch"
          }
        }
        """#

    package static let stop = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afab-6afe-72d0-852f-8112fab7f372",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "Stop",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "stop_hook_active": false,
          "last_assistant_message": "MANGO-41"
        }
        """#

    package static let stopActive = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afae-4734-7633-a716-974762c3951c",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "Stop",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "stop_hook_active": true,
          "last_assistant_message": "KIWI"
        }
        """#

    package static let interrupt = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2afad-7b63-73c2-acfe-c8a1380ff619",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "Interrupt",
          "model": "gpt-6-luna",
          "permission_mode": "default"
        }
        """#

    package static let subagentStart = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2a2c1-149b-7c60-b36b-a59785fd9735.jsonl",
          "cwd": "/tmp/project",
          "agent_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "agent_type": "reviewer",
          "hook_event_name": "SubagentStart",
          "model": "gpt-6-luna",
          "permission_mode": "default"
        }
        """#

    package static let subagentPrompt = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "agent_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "agent_type": "reviewer",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2a2c1-149b-7c60-b36b-a59785fd9735.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "UserPromptSubmit",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "prompt": "Reply ok"
        }
        """#

    package static let subagentPermissionRequest = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "agent_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "agent_type": "reviewer",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2a2c1-149b-7c60-b36b-a59785fd9735.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PermissionRequest",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "Bash",
          "tool_input": {
            "command": "cat a.txt"
          }
        }
        """#

    package static let subagentPreToolUse = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "agent_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "agent_type": "reviewer",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2a2c1-149b-7c60-b36b-a59785fd9735.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PreToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "Bash",
          "tool_input": {
            "command": "cat a.txt"
          },
          "tool_use_id": "exec-5c1f"
        }
        """#

    package static let subagentStop = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "agent_transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2a2c1-149b-7c60-b36b-a59785fd9735.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "SubagentStop",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "stop_hook_active": false,
          "agent_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "agent_type": "reviewer",
          "last_assistant_message": "ok"
        }
        """#

    package static let preToolUseMCP = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PreToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "mcp__drakkar__workspace_info",
          "tool_input": {},
          "tool_use_id": "exec-77aa"
        }
        """#

    package static let postToolUseMCP = #"""
        {
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "PostToolUse",
          "model": "gpt-6-luna",
          "permission_mode": "default",
          "tool_name": "mcp__drakkar__workspace_info",
          "tool_input": {},
          "tool_response": {
            "content": [
              {
                "type": "text",
                "text": "workspace FJORD"
              }
            ]
          },
          "tool_use_id": "exec-77aa"
        }
        """#

    package static let modelRequestCompleted = #"""
        {
          "kind": "sampling",
          "request_id": "ba85e214-fb0f-4f9f-96cd-0fc95aaebbcb",
          "attempt_number": 1,
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "thread_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "cwd": "/tmp/project",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "model": "gpt-6-luna",
          "hook_event_name": "PostModelRequest",
          "status": "completed",
          "error": null,
          "token_usage": {
            "input_tokens": 1,
            "cached_input_tokens": 0,
            "cache_write_input_tokens": 0,
            "output_tokens": 1,
            "reasoning_output_tokens": 0,
            "total_tokens": 2
          },
          "response_id": "r1798026892606293000"
        }
        """#

    package static let modelRequestFailed = #"""
        {
          "kind": "sampling",
          "request_id": "ba85e214-fb0f-4f9f-96cd-0fc95aaebbcb",
          "attempt_number": 1,
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "thread_id": "01a2afab-6772-7133-9368-21f24950978b",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "cwd": "/tmp/project",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "model": "gpt-6-luna",
          "hook_event_name": "PostModelRequest",
          "status": "failed",
          "error": "You’ve hit your usage limit.",
          "token_usage": null,
          "response_id": null
        }
        """#

    package static let subagentModelRequestCompleted = #"""
        {
          "kind": "sampling",
          "request_id": "ba85e214-fb0f-4f9f-96cd-0fc95aaebbcb",
          "attempt_number": 1,
          "session_id": "01a2afab-6772-7133-9368-21f24950978b",
          "thread_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "turn_id": "01a2a2c1-14ac-78d1-ac9f-58eb97654da7",
          "cwd": "/tmp/project",
          "transcript_path": "/tmp/codex-home/sessions/2026/12/26/rollout-2026-12-26T03-06-15-01a2afab-6772-7133-9368-21f24950978b.jsonl",
          "model": "gpt-6-luna",
          "agent_id": "01a2a2c1-149b-7c60-b36b-a59785fd9735",
          "agent_type": "reviewer",
          "hook_event_name": "PostModelRequest",
          "status": "completed",
          "error": null,
          "token_usage": {
            "input_tokens": 1,
            "cached_input_tokens": 0,
            "cache_write_input_tokens": 0,
            "output_tokens": 1,
            "reasoning_output_tokens": 0,
            "total_tokens": 2
          },
          "response_id": "r1798026892606293001"
        }
        """#
}
