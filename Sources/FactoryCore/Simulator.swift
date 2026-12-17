import Foundation

/// A scripted run that exercises every visual state. Fed through `FactoryStore.ingest`, like real hooks.
public enum Simulator {
    public static let cwd = "/tmp/ai-industry-simulator"

    /// (seconds to wait before the event, event)
    public static func script(session s: String = "simulator") -> [(TimeInterval, HookEvent)] {
        func ev(_ name: String, _ tool: String? = nil, _ input: [String: Any] = [:], agent: String? = nil,
                type: String? = nil, response: String? = nil) -> HookEvent {
            var d: [String: Any] = ["session_id": s, "hook_event_name": name, "cwd": cwd]
            if let tool { d["tool_name"] = tool; d["tool_input"] = input }
            if let agent { d["agent_id"] = agent }
            if let type { d["agent_type"] = type }
            if let response { d["tool_response"] = response }
            return HookEvent(d)!
        }
        return [
            (0.5, ev("SessionStart")),
            (0.8, ev("PreToolUse", "Read", ["file_path": "/src/App.swift"])),
            (0.8, ev("PostToolUse", "Read", ["file_path": "/src/App.swift"], response: "212 lines")),
            (0.6, ev("PreToolUse", "Grep", ["pattern": "FactoryStore"])),
            (0.8, ev("PostToolUse", "Grep", ["pattern": "FactoryStore"], response: "4 matches")),
            (0.6, ev("PreToolUse", "Edit", ["file_path": "/src/App.swift"])),
            (1.0, ev("PostToolUse", "Edit", ["file_path": "/src/App.swift"], response: "ok")),
            (0.6, ev("SubagentStart", agent: "a1", type: "Explore")),
            (0.6, ev("SubagentStart", agent: "a2", type: "code-reviewer")),
            (0.6, ev("PreToolUse", "Glob", ["pattern": "**/*.swift"], agent: "a1", type: "Explore")),
            (0.6, ev("PreToolUse", "Read", ["file_path": "/src/Store.swift"], agent: "a2", type: "code-reviewer")),
            (0.8, ev("PostToolUse", "Glob", ["pattern": "**/*.swift"], agent: "a1", type: "Explore", response: "9 files")),
            (0.6, ev("PreToolUse", "Bash", ["command": "swift test"])),
            (0.4, ev("PermissionRequest", "Bash", ["command": "swift test"])),
            (3.0, ev("PostToolUse", "Bash", ["command": "swift test"], response: "All tests passed")),
            (0.8, ev("PostToolUse", "Read", ["file_path": "/src/Store.swift"], agent: "a2", type: "code-reviewer", response: "ok")),
            (0.8, ev("SubagentStop", agent: "a1", type: "Explore")),
            (0.8, ev("SubagentStop", agent: "a2", type: "code-reviewer")),
            (0.8, ev("Stop")),
        ]
    }
}
