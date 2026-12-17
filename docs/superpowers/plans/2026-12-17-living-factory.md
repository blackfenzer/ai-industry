# Living Factory Floor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the floor into one production row per chat and per subagent, fed by a left bus. Machined buildings, crates on belts, and per-machine and event effects, all within the 120 Hz rules.

**Architecture:**
- `FactoryCore` replaces the shared stations and specialists with `Line`s. A line is a row: an unloader plus 3 stations.
- `FactoryLayout` becomes a row layout that also returns crate paths.
- `FactoryView` keeps its 3 layers. Textures go in the static layer; every effect is a pure function of `timeline.date` and event timestamps in the motion layer.

**Tech Stack:** Swift 6 / SwiftPM, SwiftUI `Canvas` + `TimelineView`, Swift Testing. Command Line Tools only.

**Spec:** `docs/superpowers/specs/2026-12-17-living-factory-design.md` (and `docs/SPEC.md` §1.5–1.6)

## Global Constraints
- Rule 1.6: grid, static and motion layers. Motion is computed only from `timeline.date` and event timestamps. Nothing mutates state per frame.
- `git` and JSON stay off the main thread. That's unchanged: `HookServer` queue plus `GitRoot`.
- Use the palette from §1.5 only.
- No game art: every texture is drawn in code.
- Views use `@ViewState`, not `@State`, so the build works with Command Line Tools.
- `--snapshot` and `--bench` keep working. The bench target is motion layer p95 < 1 ms with 10 active rows.
- Idle timeline: `.animation(minimumInterval: 1.0 / 15)`. Display rate whenever anything moves.

## Review Focus
1. **A subagent event arrives before its `SubagentStart`, or after its chat's `SessionEnd`.** Expected: the line is created on demand under the right chat, and there's no crash. Test: `agentLineCreatedOnDemandUnderItsChat`, Task 1.
2. **`SessionEnd` while a crate is mid-flight on that row.** Expected: the row disappears and nothing indexes a missing row. Test: `crateForRemovedRowIsIgnored`, Task 4. The motion layer looks rows up by line id, never by a stale index.
3. **20+ rows.** Expected: the floor grows, the scroll works, and the bench stays under budget. Test: `--bench` with 10 rows, Task 4.
4. **Two chats in the same repo.** Expected: two chat rows, never merged. Test: `twoChatsGetTwoRows`, Task 1.
5. **`PostToolUse` with no matching `PreToolUse`** (the app started mid-call). Expected: an outbound crate and `+1`, no inbound crate, no crash. Covered by `ingest` creating lines on demand, Task 1.

---

### Task 1: Line model and routing

**Files:**
- Modify: `Sources/FactoryCore/FactoryStore.swift`
- Modify: `Sources/FactoryCore/Simulator.swift`. Keep its events; check it still drives 1 chat + 2 agents.
- Test: `Tests/FactoryCoreTests/FactoryCoreTests.swift`. Replace the specialist-based tests.

**Interfaces:**
- Produces:
  - `Facility.Kind`: `.pac`, `.unloader(line: String)`, `.station(line: String, Station)`.
  - `Facility` gains `lastResultAt: Date?`.
  - `public struct Line: Identifiable, Sendable` with:
    - `id: String` (the `agent_id` or `session_id`);
    - `kind: Line.Kind` (`.chat` or `.agent`);
    - `sessionID: String`;
    - `label: String`, `"CHAT-01"` or the agent type uppercased;
    - `unloader: Facility`;
    - `stations: [Facility]`, 3, in `Station.allCases` order;
    - `spawnedAt: Date`;
    - `finishedAt: Date?`.
  - `Factory` gains `lines: [Line]` (a chat, then its agents in spawn order), `delivered: Int` and `lastDeliveryAt: Date?`. It drops `stations` and `specialists`.
  - `Factory.subscript(kind:) -> Facility?` and `Factory.all` now cover the PAC plus every line facility.
  - `FactoryStore.ingest` keeps its signature.

- [ ] **Step 1: Write failing tests.** All use `FactoryStore()` and the existing `ev(...)` helper:
  - `repeatedEditsReuseOneStationPerRow`: 10 `PreToolUse/Edit`, then 2 `SubagentStart` (`a1`, `a2`), then 1 `PreToolUse/mcp__x__y`. Expect:
    - `lines.count == 3`;
    - `lines[0].stations[Station.fabricator.rawValue].logs.count == 10`;
    - `lines.map(\.kind) == [.chat, .agent, .agent]`;
    - `lines[0].unloader.logs.count == 1` (the MCP call).
  - `twoChatsGetTwoRows`: `SessionStart` for `s1` and `s2`, same cwd. Expect `lines.count == 2`, labels `["CHAT-01", "CHAT-02"]`.
  - `agentLineCreatedOnDemandUnderItsChat`: chat `s1`, chat `s2`, then `PreToolUse/Read` with `agent:"late", session:"s1"`. Expect lines in id order `["s1", "late", "s2"]`.
  - `sessionEndRemovesChatAndItsAgents`: `s1` with agent `a1`, plus `s2`. After `SessionEnd s1`, expect ids `["s2"]`.
  - `subagentStopMarksLineFinished`: expect `finishedAt != nil`.
  - `postToolUseDelivers`: expect `delivered == 1`, the station's `lastResultAt == now`, and `lastDeliveryAt == now + 1`.
  - Update `permissionClogsAndPostToolClears` and `simulatorRunsToACleanFinish` to address `lines[0].stations[...]`. The simulator now ends with 3 lines, the 2 agent lines finished.
- [ ] **Step 2: Run** `swift test`. Expected: the new tests fail to compile or fail.
- [ ] **Step 3: Implement the model and routing.**
  - The row id is `e.agentID ?? e.sessionID`.
  - Unmapped tools target `.unloader(line:)`.
  - A new agent line is inserted after the last line whose `sessionID == e.sessionID`.
  - Chat labels count up per factory and are never reused.
  - `PostToolUse`/`PostToolUseFailure` set `lastResultAt = now`, `delivered += 1`, and `lastDeliveryAt = now + 1` (the crate's travel time).
  - `Stop` idles that session's lines only. This removes the old ponytail note.
- [ ] **Step 4: Run** `swift test`. Expected: all pass. The app target won't build until Task 3; check with `swift build --target FactoryCore`.
- [ ] **Step 5: Commit** `feat(core): one line per chat and subagent`

### Task 2: Row layout and crate paths

**Files:**
- Modify: `Sources/FactoryCore/Layout.swift`
- Test: `Tests/FactoryCoreTests/FactoryCoreTests.swift`

**Interfaces:**
- Consumes: `Station`.
- Produces:
  - `Node`: `.pac`, `.unloader(Int)`, `.station(Int, Station)`, `.stash`, where `Int` is the row index.
  - `FactoryLayout(rows: Int)` with `rects`, `belts: [Belt]` (static tracks), `size`, `node(at:)`, and `rowCenterY(_ r: Int) -> CGFloat`.
  - `func inbound(row: Int, station: Station) -> Belt`
  - `func outbound(row: Int, station: Station) -> Belt`
  - `Belt` is unchanged (`points`, `length`, `point(at:)`).

- [ ] **Step 1: Write failing tests:**
  - `rowLayoutMatchesSpec`, with `rows: 3`. Expect:
    - PAC is `TileRect(x:1,y:1,w:4,h:3)`;
    - `.unloader(r)` is `(4, 5+4r, 2, 3)`;
    - stations sit at x 8 / 13 / 18, 4×3;
    - `.stash` is `(25,5,3,3)`;
    - `size == CGSize(width: 30, height: 18)`.
  - `beltsAreOrthogonalAndClear`: every segment is horizontal or vertical. No vertical run intersects a rect it doesn't start or end at. Horizontal chain belts touch only their two neighbours.
  - `inboundStartsAtPacEndsAtStation`, with `inbound(row:1, station:.fabricator)`: first point `(2.5, 4)`, last point `(13, rowCenterY(1))`.
  - `outboundEndsAtStash`, with `outbound(row:2, station:.scanner)`: first point `(12, rowCenterY(2))`, last point `(25, 6.5)`.
- [ ] **Step 2: Run** `swift test`. Expected: fail.
- [ ] **Step 3: Implement.**
  - The bus lane is at x = 2.5. The collector lane is at x = 23.5 and runs up to the Stash centerline (6.5).
  - Each row's static belts are: bus tee → unloader, unloader → Scanner, Scanner → Fabricator, Fabricator → Test Rig, Test Rig → collector → Stash.
  - `inbound` is `[(2.5,4), (2.5,cy), (stationX,cy)]`.
  - `outbound` is `[(stationRight,cy), (23.5,cy), (23.5,6.5), (25,6.5)]`. Drop the zero-length points.
- [ ] **Step 4: Run** `swift test`. Expected: pass.
- [ ] **Step 5: Commit** `feat(core): row layout with bus, collector and crate paths`

### Task 3: Machined static layer

**Files:**
- Modify: `Sources/AIIndustry/FactoryView.swift`. Static layer, hit-testing (`node → Facility.Kind` via `factory.lines[r]`), and the inspector for unloader facilities.
- Create: `Sources/AIIndustry/Machinery.swift`, holding the drawing helpers so `FactoryView.swift` stays readable.

**Interfaces:**
- Consumes: `FactoryLayout(rows:)`, `Factory.lines`, `Line`, `Facility`.
- Produces, in `Machinery.swift`, as `GraphicsContext` extension methods:
  - `drawBuilding(_ rect: CGRect, accent: Color, code: String, title: String, detail: String, symbol: String, status: FacilityStatus, selected: Bool, dim: Bool)`;
  - `drawSocket(at: CGPoint, inbound: Bool)`;
  - `drawBus(_ belt: Belt)`;
  - `drawJunction(at: CGPoint)`.

- [ ] **Step 1: Implement `drawBuilding`:**
  - a beveled panel: 1 pt `edge`-color highlight top and left, a `#0F1214` shade bottom and right;
  - L-shaped corner brackets in `accent`, 8 pt long and 2 pt thick;
  - notched side rails: 6 pt strips with a 1 pt notch every 8 pt;
  - a round 28 pt badge with an `accent` ring and the SF Symbol;
  - the existing code, title, detail and status strips;
  - `dim` draws at 50% opacity for finished agent rows.
- [ ] **Step 2: Implement `drawSocket`:** a 12×14 metal block protruding 4 pt past the building edge, with an inner slot and a `▸` notch.
- [ ] **Step 3: Rewire the static Canvas** to draw belts, then buildings, then sockets and junction tiles at each bus tee, from `FactoryLayout(rows: factory.lines.count)`. Unloader title: the line's `label`. Unloader symbols: `bubble.left` for a chat, `person.crop.square` for an agent.
- [ ] **Step 4: Verify** with `swift build && .build/debug/AIIndustry --snapshot docs/images/factory.png`, then open the PNG. Expected:
  - 3 rows: a chat plus 2 agents;
  - a bus on the left with tees;
  - a collector into the Stash;
  - buildings with brackets, rails and sockets;
  - no overlaps.
- [ ] **Step 5: Commit** `feat(ui): machined buildings, sockets and bus layout`

### Task 4: Motion effects and idle heartbeat

**Files:**
- Modify: `Sources/AIIndustry/FactoryView.swift` (motion layer, `moving`, the bench with 10 rows)
- Modify: `Sources/AIIndustry/Machinery.swift` (effect helpers)

**Interfaces:**
- Consumes: `layout.inbound`/`outbound`, `Facility.lastPacket`/`lastResultAt`, `Line.spawnedAt`, `Factory.lastDeliveryAt`.
- Produces: `func crateProgress(sent: Date, now: Date, duration: TimeInterval = 1) -> Double?`, which is nil outside [0, 1). Put it in `FactoryCore/Layout.swift` so it can be tested.

- [ ] **Step 1: Write failing tests:**
  - `crateProgressWindow`: at `sent - 0.1` the result is nil, at `sent + 0.5` it is `0.5`, and at `sent + 1.0` it is nil.
  - `crateForRemovedRowIsIgnored`: compute crate targets from `factory.lines` with `lines.indices`. A removed line yields no crate.
- [ ] **Step 2: Implement the effects.** Each is a pure function of `t` and timestamps:
  - **Chevrons:** keep today's chevrons on every row belt. A belt is active (yellow, scrolling at 40 pt/s) when its downstream facility is active. It is clogged (red, frozen, flashing at 1 Hz) when that facility is clogged.
  - **Crates:** a 10×10 crate with a 3-ghost trail. Hide it while it's inside any building rect.
  - **Port flash:** flash for 250 ms when crate progress passes a socket's distance along the path.
  - **Scanner:** a scan line, a cyan line at 30% opacity sweeping top to bottom every 1.2 s.
  - **Fabricator:** stripes scrolling in the status strip at 20 pt/s.
  - **Test Rig:** a 3-bar equalizer (heights from `sin` at 3 phases) plus a `▌` cursor blinking at 2 Hz.
  - **PAC:** a heartbeat LED, alpha `0.35 + 0.65 * (0.5 + 0.5 * sin(2πt/3))`.
  - **Spawn:** for 300 ms after `spawnedAt`, a `floor`-colored cover at alpha `1 - p` over the row, and brackets offset by `12 * (1 - p)`.
  - **Stash:** a 250 ms cyan top-bar flash at `lastDeliveryAt`, and a `+1` rising 20 pt and fading over 0.8 s.
  - **Clog ring:** a 1.6 s loop; the ring grows 0→40 pt beyond the building rect while alpha fades 0.6→0.
- [ ] **Step 3:** Set `moving` to true when any facility is active or clogged, or a crate, spawn or stash effect is in its window. Use `TimelineView(.animation(minimumInterval: moving ? nil : 1.0 / 15))`.
- [ ] **Step 4: Bench with 10 active rows.** `benchmark()` builds 10 chat lines, each with a fresh `PreToolUse/Bash` and one clogged. Run `swift build -c release && .build/release/AIIndustry --bench`. Expected: p95 < 1 ms. Then run `swift test`; all pass.
- [ ] **Step 5: Snapshot and commit.** Run `--snapshot`, check crates, rings and the scan line in the PNG, then commit `feat(ui): crates, machine motion, spawn/stash/clog effects`.

### Task 5: Docs and release notes

**Files:**
- Modify: `docs/SPEC.md` (§1.2–1.4 now point to the living-factory design for the row layout), `CHANGELOG.md` (`Unreleased`), `README.md` (refresh the screenshot caption).

- [ ] **Step 1:** Make the edits above.
- [ ] **Step 2:** Run `swift test && scripts/bundle.sh`. Expected: pass, and a ZIP is built.
- [ ] **Step 3:** Commit `docs: living factory layout`, push to `main`, and confirm CI is green with `gh run watch`.
