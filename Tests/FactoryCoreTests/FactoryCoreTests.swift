import CryptoKit
import Foundation
import Testing
@testable import FactoryCore

private func ev(_ name: String, _ tool: String? = nil, cwd: String = "/tmp/ai-industry-test", agent: String? = nil,
                session: String = "s1") -> HookEvent {
    var d: [String: Any] = ["session_id": session, "hook_event_name": name, "cwd": cwd]
    if let tool { d["tool_name"] = tool; d["tool_input"] = ["file_path": "/x/App.swift", "command": "swift test"] }
    if let agent { d["agent_id"] = agent; d["agent_type"] = "Explore" }
    return HookEvent(d)!
}

// MARK: REQ-01 hook server

@Test func serverAcceptsEventAndRejectsBadJSON() async throws {
    let (stream, cont) = AsyncStream.makeStream(of: HookEvent.self)
    let server = try HookServer(port: 0) { e, _ in cont.yield(e) }
    let port = try await server.start()
    defer { server.stop() }

    func post(_ body: String, path: String = "/events", type: String = "application/json",
              origin: String? = nil) async throws -> (Int, String) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = "POST"
        req.setValue(type, forHTTPHeaderField: "Content-Type")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
    }

    let ok = try await post(#"{"session_id":"s1","hook_event_name":"SessionStart","cwd":"/tmp"}"#)
    #expect(ok.0 == 200)
    #expect(ok.1 == "{}")
    var it = stream.makeAsyncIterator()
    let event = try #require(await it.next())
    let store = await FactoryStore()
    await store.ingest(event)
    #expect(await store.factories.first?.sessions.count == 1)

    #expect(try await post("not json").0 == 400)
    #expect(try await post("{}", path: "/nope").0 == 404)
    // A web page can't forge events: browsers send Origin, and can't send JSON cross-origin without preflight.
    let valid = #"{"session_id":"x","hook_event_name":"Stop","cwd":"/tmp"}"#
    #expect(try await post(valid, origin: "https://evil.example").0 == 403)
    #expect(try await post(valid, type: "text/plain").0 == 415)
}

@Test func parserWaitsForBodyAndCapsSize() {
    let head = "POST /events HTTP/1.1\r\nContent-Length: 4\r\n\r\n"
    #expect(HookServer.parse(Data((head + "ab").utf8)) == .incomplete)
    if case let .request(m, p, _, body) = HookServer.parse(Data((head + "abcd").utf8)) {
        #expect(m == "POST" && p == "/events" && body == Data("abcd".utf8))
    } else { Issue.record("expected request") }
    #expect(HookServer.parse(Data("POST /events HTTP/1.1\r\nContent-Length: 9999999\r\n\r\n".utf8)) == .tooLarge)
}

// MARK: REQ-02 git-root grouping

@Test @MainActor func worktreesShareOneFactory() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let repo = tmp.appendingPathComponent("repo-a"), plain = tmp.appendingPathComponent("plain")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    func git(_ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path, "-c", "user.email=t@t", "-c", "user.name=t"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }
    try git("init", "-q")
    try git("commit", "-q", "--allow-empty", "-m", "init")
    let wt = tmp.appendingPathComponent("repo-a-wt")
    try git("worktree", "add", "-q", wt.path)

    let store = FactoryStore()
    store.ingest(ev("SessionStart", cwd: repo.path, session: "a"))
    store.ingest(ev("SessionStart", cwd: wt.path, session: "b"))
    store.ingest(ev("SessionStart", cwd: plain.path, session: "c"))
    #expect(store.factories.count == 2)
    #expect(store.factories.first { $0.name == "repo-a" }?.sessions.count == 2)
}

// MARK: REQ-03 stations vs specialists

@Test @MainActor func repeatedEditsReuseOneStation() throws {
    let store = FactoryStore()
    for _ in 0..<10 { store.ingest(ev("PreToolUse", "Edit")) }
    store.ingest(ev("SubagentStart", agent: "a1"))
    store.ingest(ev("SubagentStart", agent: "a2"))
    store.ingest(ev("PreToolUse", "mcp__x__y"))
    let f = try #require(store.factories.first)
    #expect(f.stations.count == 3)
    #expect(f.specialists.count == 2)
    #expect(f.stations[Station.fabricator.rawValue].logs.count == 10)
    #expect(f.all.count == 6)  // PAC + 3 stations + 2 specialists; MCP tool made nothing
}

@Test @MainActor func permissionClogsAndPostToolClears() throws {
    let store = FactoryStore()
    var notes: [String] = []
    store.onNotify = { title, _, _ in notes.append(title) }
    store.ingest(ev("PreToolUse", "Bash"))
    store.ingest(ev("PermissionRequest", "Bash"))
    #expect(store.factories[0].stations[Station.testRig.rawValue].status == .clogged)
    #expect(store.factories[0].status == .clogged)
    #expect(store.cloggedCount == 1)
    store.ingest(ev("PostToolUse", "Bash"))
    #expect(store.factories[0].stations[Station.testRig.rawValue].status == .idle)
    #expect(store.cloggedCount == 0)
    #expect(notes == ["ai-industry-test — TEST RIG needs approval"])
}

@Test @MainActor func subagentToolsRouteToTheirSpecialist() throws {
    let store = FactoryStore()
    store.ingest(ev("PreToolUse", "Read", agent: "late"))  // no SubagentStart seen: created on demand
    let f = try #require(store.factories.first)
    #expect(f.specialists.count == 1)
    #expect(f.stations[Station.scanner.rawValue].logs.isEmpty)
}

@Test func layoutIsOrthogonalAndPlacesSpecialists() {
    let layout = FactoryLayout(specialists: 3)
    for n in 0..<3 { #expect(layout.rects[.specialist(n)] == TileRect(x: 16, y: 16 + 4 * n, w: 4, h: 3)) }
    for belt in layout.belts {
        for (a, b) in zip(belt.points, belt.points.dropFirst()) { #expect(a.x == b.x || a.y == b.y) }
        #expect(belt.points.first!.x == CGFloat(layout.rects[belt.from]!.x + layout.rects[belt.from]!.w))
        #expect(belt.points.last!.x == CGFloat(layout.rects[belt.to]!.x))
    }
    // No belt's vertical run passes through a facility it doesn't connect.
    for belt in layout.belts {
        for (a, b) in zip(belt.points, belt.points.dropFirst()) where a.x == b.x {
            let seg = CGRect(x: a.x - 0.01, y: min(a.y, b.y), width: 0.02, height: abs(a.y - b.y))
            for (node, r) in layout.rects where node != belt.from && node != belt.to {
                #expect(!seg.intersects(r.cg), "belt \(belt.from)->\(belt.to) crosses \(node)")
            }
        }
    }
}

// MARK: REQ-04 simulator

@Test @MainActor func simulatorRunsToACleanFinish() throws {
    let store = FactoryStore()
    var sawClog = false
    for (_, e) in Simulator.script() {
        store.ingest(e)
        sawClog = sawClog || store.cloggedCount > 0
    }
    let f = try #require(store.factories.first)
    #expect(sawClog)
    #expect(f.status == .idle)
    #expect(f.specialists.count == 2)
    #expect(f.specialists.allSatisfy { $0.status == .complete })
    #expect(f.stations[Station.testRig.rawValue].result == "All tests passed")
}

// MARK: REQ-06 jump + updater trust

@Test func unknownHostAppIsNil() {
    #expect(Update.runningApp("com.example.notrunning") == nil)
    #expect(Update.runningApp(nil) == nil)
}

@Test func versionsCompareNumerically() {
    #expect(Update.isNewer("0.10.0", than: "0.9.9"))
    #expect(Update.isNewer("1.0", than: "0.9.9"))
    #expect(!Update.isNewer("0.1.0", than: "0.1"))
    #expect(!Update.isNewer("latest", than: "0.1.0"))
}

@Test func signedChecksumsVerifyAndBindVersion() throws {
    let key = Curve25519.Signing.PrivateKey()
    let text = "AI Industry 1.2.3\nabc123  AI-Industry-1.2.3-macos-arm64.zip\n"
    let sig = try key.signature(for: Data(text.utf8))
    let pub = key.publicKey.rawRepresentation
    #expect(Update.verify(Data(text.utf8), signature: sig, publicKey: pub))
    #expect(!Update.verify(Data((text + "x").utf8), signature: sig, publicKey: pub))
    #expect(Update.checksums(text, version: "1.2.3")?["AI-Industry-1.2.3-macos-arm64.zip"] == "abc123")
    #expect(Update.checksums(text, version: "1.2.4") == nil)
    #expect(Update.publicKey.count == 32)
}
