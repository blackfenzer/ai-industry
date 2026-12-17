import Foundation
import Observation

public enum Station: Int, CaseIterable, Sendable {
    case scanner, fabricator, testRig

    public init?(tool: String) {
        switch tool {
        case "Read", "Glob", "Grep", "WebSearch", "WebFetch", "LS": self = .scanner
        case "Edit", "Write", "MultiEdit", "NotebookEdit": self = .fabricator
        case "Bash": self = .testRig
        default: return nil
        }
    }

    public var title: String { ["SCANNER", "FABRICATOR", "TEST RIG"][rawValue] }
}

public enum FacilityStatus: Sendable { case idle, active, clogged, complete }

public enum FactoryStatus: String, Sendable { case running = "RUNNING", clogged = "CLOGGED", idle = "IDLE" }

public struct Facility: Identifiable, Sendable {
    public enum Kind: Hashable, Sendable { case pac, station(Station), specialist(String) }

    public let kind: Kind
    public var id: Kind { kind }
    public var title: String
    public var code: String
    public var status: FacilityStatus = .idle
    public var action = ""
    public var logs: [String] = []
    public var input: String?
    public var result: String?
    /// When the last packet was sent along the belt into this facility.
    public var lastPacket: Date?

    static let maxLogs = 200

    mutating func log(_ line: String, at now: Date) {
        logs.append("\(now.formatted(date: .omitted, time: .standard))  \(line)")
        if logs.count > Self.maxLogs { logs.removeFirst(logs.count - Self.maxLogs) }
    }
}

public struct Factory: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// session_id → host app bundle id ("" when unknown).
    public var sessions: [String: String] = [:]
    public var pac: Facility
    public var stations: [Facility]
    public var specialists: [Facility] = []

    init(id: String, name: String) {
        self.id = id
        self.name = name
        pac = Facility(kind: .pac, title: "PAC CORE", code: "PAC-00")
        stations = Station.allCases.map {
            Facility(kind: .station($0), title: $0.title, code: String(format: "FAC-%02d", $0.rawValue + 1))
        }
    }

    public var all: [Facility] { [pac] + stations + specialists }

    public var status: FactoryStatus {
        if all.contains(where: { $0.status == .clogged }) { return .clogged }
        if all.contains(where: { $0.status == .active }) { return .running }
        return .idle
    }

    /// Sessions plus subagents that are still working.
    public var activeCount: Int {
        sessions.count + specialists.filter { $0.status == .active || $0.status == .clogged }.count
    }

    public var hostBundle: String? { sessions.values.first { !$0.isEmpty } }

    public subscript(kind: Facility.Kind) -> Facility? {
        switch kind {
        case .pac: pac
        case .station(let s): stations[s.rawValue]
        case .specialist: specialists.first { $0.kind == kind }
        }
    }

    /// Applies `change` to the facility, creating a specialist on first sight (the app may start mid-run).
    mutating func update(_ kind: Facility.Kind, agentType: String?, _ change: (inout Facility) -> Void) {
        switch kind {
        case .pac: change(&pac)
        case .station(let s): change(&stations[s.rawValue])
        case .specialist:
            if let i = specialists.firstIndex(where: { $0.kind == kind }) {
                change(&specialists[i])
            } else {
                var f = Facility(kind: kind, title: (agentType ?? "subagent").uppercased(),
                                 code: String(format: "SPC-%02d", specialists.count + 1))
                f.status = .active
                change(&f)
                specialists.append(f)
            }
        }
    }
}

@MainActor
@Observable
public final class FactoryStore {
    public private(set) var factories: [Factory] = []
    /// (title, body, session_id) for a user-facing notification.
    @ObservationIgnored public var onNotify: ((String, String, String) -> Void)?
    @ObservationIgnored public var onChange: (() -> Void)?
    public nonisolated let resolver: GitRoot

    public init(resolver: GitRoot = GitRoot()) { self.resolver = resolver }

    public var cloggedCount: Int { factories.reduce(0) { $0 + $1.all.filter { $0.status == .clogged }.count } }

    public func hostBundle(session: String) -> String? {
        factories.lazy.compactMap { $0.sessions[session] }.first { !$0.isEmpty }
    }

    /// Pass `identity` resolved off the main thread (the app does); without it git runs here, which is fine for tests.
    public func ingest(_ e: HookEvent, hostBundle: String? = nil, identity: GitRoot.Identity? = nil, now: Date = Date()) {
        let (id, name) = identity ?? resolver.identity(for: e.cwd)
        let index = factories.firstIndex { $0.id == id } ?? {
            factories.append(Factory(id: id, name: name))
            return factories.count - 1
        }()
        var f = factories[index]
        if e.name != "SessionEnd" { f.sessions[e.sessionID] = hostBundle ?? f.sessions[e.sessionID] ?? "" }

        let tool = e.toolName ?? ""
        let target: Facility.Kind = e.agentID.map { .specialist($0) }
            ?? Station(tool: tool).map { .station($0) }
            ?? .pac
        var notify: (String, String)?

        switch e.name {
        case "PreToolUse":
            f.update(target, agentType: e.agentType) {
                // Unmapped tools (MCP, Task, …) only log on the PAC; they don't light it up.
                if target != .pac { $0.status = .active }
                $0.action = e.summary.isEmpty ? tool : "\(tool): \(e.summary)"
                $0.input = e.input
                $0.lastPacket = now
                $0.log("▸ \($0.action)", at: now)
            }
        case "PostToolUse", "PostToolUseFailure":
            f.update(target, agentType: e.agentType) {
                // A subagent keeps working between tools; only SubagentStop finishes it.
                if case .specialist = target { $0.status = .active } else { $0.status = .idle }
                $0.result = e.result
                $0.log(e.name == "PostToolUse" ? "✓ \(tool)" : "✗ \(tool) failed", at: now)
            }
        case "PermissionRequest":
            var title = ""
            f.update(target, agentType: e.agentType) {
                $0.status = .clogged
                $0.input = e.input
                $0.log("⚠ \(tool) needs approval", at: now)
                title = $0.title
            }
            notify = ("\(f.name) — \(title) needs approval", e.summary.isEmpty ? tool : "\(tool): \(e.summary)")
        case "SubagentStart":
            f.update(target, agentType: e.agentType) { $0.lastPacket = now; $0.log("spawned", at: now) }
            f.pac.log("spawned \(e.agentType ?? "subagent")", at: now)
        case "SubagentStop":
            f.update(target, agentType: e.agentType) {
                $0.status = .complete
                $0.action = "done"
                $0.result = e.result ?? $0.result
                $0.log("■ finished", at: now)
            }
        case "Stop":
            // ponytail: idles the whole factory even if another session in the same repo is still busy.
            f.pac.status = .idle
            for i in f.stations.indices { f.stations[i].status = .idle }
            for i in f.specialists.indices where f.specialists[i].status != .complete { f.specialists[i].status = .idle }
            f.pac.log("■ workflow finished", at: now)
            notify = ("\(f.name) — finished", "Claude Code stopped and is waiting for you.")
        case "SessionEnd":
            f.sessions[e.sessionID] = nil
            f.pac.log("session ended", at: now)
        default:
            f.pac.log("\(e.name)\(tool.isEmpty ? "" : " \(tool)")", at: now)
        }

        factories[index] = f
        if let notify { onNotify?(notify.0, notify.1, e.sessionID) }
        onChange?()
    }
}
