import Foundation

/// One Claude Code hook payload, reduced to the fields the monitor uses.
public struct HookEvent: Sendable {
    public var sessionID: String
    public var name: String
    public var cwd: String?
    public var toolName: String?
    public var agentID: String?
    public var agentType: String?
    /// Pretty JSON of `tool_input`.
    public var input: String?
    /// Short human label for the action, e.g. `App.swift` or `swift test`.
    public var summary: String
    /// `tool_response`, `error` or `last_assistant_message`, whichever the event carries.
    public var result: String?

    public init?(json: Data) {
        guard let d = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return nil }
        self.init(d)
    }

    public init?(_ d: [String: Any]) {
        guard let sid = d["session_id"] as? String, let name = d["hook_event_name"] as? String else { return nil }
        sessionID = sid
        self.name = name
        cwd = d["cwd"] as? String
        toolName = d["tool_name"] as? String
        agentID = (d["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        agentType = d["agent_type"] as? String
        let toolInput = d["tool_input"] as? [String: Any] ?? [:]
        input = d["tool_input"].map(Self.render)
        summary = Self.summarize(toolInput)
        result = (d["tool_response"] ?? d["error"] ?? d["last_assistant_message"]).map(Self.render)
    }

    static func summarize(_ input: [String: Any]) -> String {
        if let p = input["file_path"] as? String ?? input["notebook_path"] as? String {
            return (p as NSString).lastPathComponent
        }
        for key in ["command", "pattern", "url", "query", "description", "prompt"] {
            if let s = input[key] as? String { return String(s.prefix(60)) }
        }
        return ""
    }

    static func render(_ v: Any) -> String {
        let s: String
        if let str = v as? String {
            s = str
        } else if JSONSerialization.isValidJSONObject(v),
                  let data = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys]) {
            s = String(decoding: data, as: UTF8.self)
        } else {
            s = String(describing: v)
        }
        return String(s.prefix(20_000))
    }
}
