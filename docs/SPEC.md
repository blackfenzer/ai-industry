# AI Industry — Native macOS Agent Factory Monitor (Build Prompt)

Build a native macOS 14+ app in **Swift (SwiftUI + minimal AppKit)** that watches live Claude Code sessions through HTTP hooks and draws each one as a strict 2D top-down industrial production line, in the visual grammar of a factory-automation game's top-view mode (flat tiles, orthogonal belts, boxy facilities).

The app only **observes**. It never approves, denies, or changes anything Claude Code does.

## 0. Constraints (read first)

- **Toolchain:** Command Line Tools only (Swift 6.x, **no Xcode**). Use **SwiftPM** (`Package.swift`) and **Swift Testing** (`import Testing`), not XCTest. Do not create an `.xcodeproj`. On newer SDKs `@State` is a macro whose plugin ships only with Xcode, so views use the `ViewState` typealias for the same property wrapper.
- **Distribution:** GitHub Actions CI on every PR. Pushing a `v*` tag makes a draft release with an Ed25519-signed checksum list. There's a one-line `scripts/install.sh` and a signed in-app updater. See [RELEASE.md](RELEASE.md).
- **App bundle:** `UNUserNotificationCenter` and a Dock icon need a real `.app` with a bundle ID. Provide `scripts/bundle.sh`. It runs `swift build -c release`, wraps the binary in `build/AIIndustry.app` with an `Info.plist` (`CFBundleIdentifier = dev.blackfenzer.aiindustry`, `LSMinimumSystemVersion = 14.0`), and ad-hoc signs it (`codesign -s -`).
- **No third-party dependencies.**
- **State lives in memory only.** Quitting the app clears it. No persistence.
- **Layout:** one executable target `AIIndustry` (UI + AppKit), one library target `FactoryCore` (server, git resolver, store, layout, simulator; no SwiftUI import), and one test target `FactoryCoreTests`. Keep the number of files small.

---

## PART 1: VISUAL SPEC

No 3D, no isometric skew, no curves or Béziers, no rounded SaaS cards.

### 1.1 Grid
- `1 tile = 32 × 32 pt` at 1.0× zoom. Zoom is clamped to 0.5×–2.0× (`MagnifyGesture`). Pan with a two-axis `ScrollView` around a `Canvas` sized to the layout's bounding box plus a 2-tile margin. No infinite canvas is needed because the layout is finite and deterministic.
- Background is `#14181A`. Minor lines every tile are `#1C2226`, 1 px. Major lines every 4 tiles are `#262F35`, 1 px, with small monospace coordinates (`0,0`, `4,0`, …) at the intersections.

### 1.2 Facilities
Every facility snaps to integer tiles and has `2pt` corners, a `1.5pt` border (`#2E373D`), and a `4pt` top header bar on a `#1B2024` surface.

| Type | Footprint | Role |
| :--- | :--- | :--- |
| **PAC** | 4×4 | One per Factory (git repo). Source of all belts. |
| **Station**: Scanner, Fabricator, Test Rig | 4×3 | Reusable, shared by all main-thread tool calls. |
| **Specialist** | 4×3 | One per subagent (`agent_id`). |
| **Splitter / Converger** | 1×1 | Fan-out to specialists and merge into the Depot. |
| **Depot** | 3×3 | Sink for finished work. |

**Ports are derived from belts, not fixed per type.** Each belt gets one output port on the source's right edge and one input port on the target's left edge. Ports on an edge are spaced evenly. A port is a `10×10pt` metallic square with a `▸` arrow.

**Inside a facility, top to bottom:**
1. A top strip (18pt) with a monospace unit code (`FAC-02 // FABRICATOR`) and a status LED.
2. The body: name, SF Symbol icon, and the current action on one line (`Edit: App.swift`, truncated with a middle ellipsis).
3. A bottom bar (16pt): an indeterminate progress bar while active, or yellow/red diagonal hazard stripes and `CLOGGED` while waiting for permission.

### 1.3 Belts
- A `10pt` track (`#232A2E`) with `1pt` rails (`#3A444A`).
- **Routing is one fixed shape: H–V–H.** A belt leaves the output port horizontally, turns down or up in a vertical lane on a tile centerline, then turns into the input port. Every turn is 90°. No pathfinding. When one source fans out, each belt gets its own lane, and the lowest output turns first, so a source's belts never overlap. Belts merging into one target may share a lane.
- **States:**
  - Idle: dim static chevrons, `#475569`.
  - Active: `#F5C518` chevrons scrolling from output to input at 40 pt/s. Each event that hits the target facility sends one `12×8pt` `#F5C518` packet along the belt over about 1 s.
  - Clogged: the belt into a clogged facility flashes `#FF4D4F` (about 1 Hz) and its chevrons freeze.
- Animate with `TimelineView(.animation)` and compute positions from time. Do not drive animation with per-frame timers. Pause the timeline when nothing is active.

### 1.4 Layout (deterministic, tile coordinates are top-left)
| Element | x | y |
| :--- | :--- | :--- |
| PAC | 2 | 5 |
| Scanner / Fabricator / Test Rig | 9 | 1 / 6 / 11 |
| Splitter | 14 | 17 |
| Specialist *n* (0-based, spawn order) | 16 | 16 + 4n |
| Converger | 21 | 8 |
| Depot | 23 | 7 |

- Belts run PAC → each Station → Converger, and PAC → Splitter → each Specialist → Converger. One belt runs Converger → Depot.
- Specialists start at y=16, below the stations, so the Station → Converger belts never cross a specialist.
- A finished specialist (`SubagentStop`) stays in place and turns cyan. Slots are never reused within a session.

### 1.5 Color tokens
Background `#14181A`, panel `#1B2024`, border `#2E373D`. Active/belt `#F5C518`. Idle/complete `#38BDF8`. Clogged `#FF4D4F`. Primary text `#F1F5F9`, secondary text `#94A3B8`.

### 1.6 120 FPS ProMotion performance rules
- Drive all belt chevron and packet motion from `TimelineView(.animation(paused: !moving))` with `timeline.date` math. Never mutate state on a timer.
- Draw in three layers:
  - **Grid:** an `Equatable` Canvas with `.drawingGroup()`. It is never redrawn by animation or store changes.
  - **Static:** belt tracks, facilities, text, icons and ports. Redrawn only when the store changes.
  - **Motion:** chevrons, packets, LED blink and progress sweep. This is the only layer drawn at display rate.
- Parse hook JSON on the `NWListener` queue, and run `git` there too (via `GitRoot`, which is thread-safe). Hop to the main actor only to apply the event.
- **Measure:** the FPS badge on the factory floor (toolbar toggle) shows real Canvas draws per second against the display's maximum rate, plus the motion layer's CPU per frame. `AIIndustry --bench` prints the same CPU figure offscreen. The CPU figure is the time to build the draw list, not GPU raster time.

---

## PART 2: FUNCTIONAL REQUIREMENTS (each has a test)

### Event model
Claude Code sends hook JSON. Read these fields, all optional except `hook_event_name` and `session_id`: `session_id`, `hook_event_name`, `cwd`, `tool_name`, `tool_input`, `tool_response`, `agent_id`, `agent_type`, `message`.

**Before building, check the current Claude Code hooks docs** (https://code.claude.com/docs/en/hooks) for the exact event names and payload fields, especially `SubagentStart`, `PermissionRequest`, `PostToolUseFailure`, the HTTP hook `headers`, and env-var interpolation. Use what the docs say if it differs from this spec, and note the difference in the PR.

| Event | Effect |
| :--- | :--- |
| Any event | Resolve the Factory from `cwd` (REQ-02) and create the session if it is unknown. The app may start mid-session, so do not rely on `SessionStart`. |
| `PreToolUse` | Route to a facility: the specialist if `agent_id` is set, otherwise the station mapped below. Set it active, append a log line, and send a packet. |
| `PostToolUse` / `PostToolUseFailure` | Set the facility idle, clear any clog, and store `tool_response` as its last Result. |
| `PermissionRequest` | Clog the facility for that tool or agent, and notify (REQ-06). |
| `SubagentStart` | Spawn one Specialist keyed by `agent_id`. |
| `SubagentStop` | Mark the Specialist complete. |
| `Stop` | Set all facilities in the session idle, and notify. |
| `SessionEnd` | Remove the session. A Factory with no sessions stays visible and shows IDLE. |

**Station mapping:** `Read`, `Glob`, `Grep`, `WebSearch`, `WebFetch`, and `LS` go to the **Scanner**. `Edit`, `Write`, `MultiEdit`, and `NotebookEdit` go to the **Fabricator**. `Bash` goes to the **Test Rig**. **Every other tool** (MCP tools, `Task`, `TodoWrite`, and so on) is logged on the PAC only and creates no facility.

Logs are capped at 200 lines per facility, dropping the oldest first.

### REQ-01: Hook server (`Network.framework`, `NWListener`)
- Bind only to `127.0.0.1:48912`. Accept `POST /events`.
- Parse just enough HTTP/1.1: the request line, the headers, and `Content-Length`. Reject bodies over 1 MB with `413`. Return `404` for other paths and `400` for invalid JSON.
- **Send `200` with `{}` before processing the event**, then hand the decoded event to the `@MainActor` store. Never return a permission decision.
- **Tests:**
  - Start the server on an ephemeral port, POST a `SessionStart` with `URLSession`, and assert `200`, body `{}`, and that one session exists.
  - POST malformed JSON and assert `400`.
  - Manual check: run `curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:48912/events -H 'Content-Type: application/json' -d '{"session_id":"s1","hook_event_name":"SessionStart","cwd":"/tmp"}'` and expect `200`.

### REQ-02: Git-root factory grouping
- Run `git -C <cwd> rev-parse --path-format=absolute --git-common-dir`, then resolve symlinks. The `--path-format=absolute` flag is required: without it git returns a relative `.git` at the repo root. Cache the result per `cwd`.
- Sessions and worktrees with the same common dir share one Factory. A non-git `cwd` gets its own Factory, keyed by the `cwd`.
- The display name is the basename of the repo root (the parent of the common dir), or of the `cwd` when it is not a git repo.
- **Test:** In a temp dir, `git init` repo A, `git worktree add` a second path, and create a plain non-git dir. Send events from all three and assert `factories.count == 2`.

### REQ-03: Reusable stations vs. dynamic specialists
- **Test:** Replay 10 `PreToolUse`/`Edit`, 2 `SubagentStart` (distinct `agent_id`s), and 1 `PreToolUse`/`mcp__x__y`. Assert `stations.count == 3`, `specialists.count == 2`, `fabricator.logs.count == 10`, and that no facility was created for the MCP tool.
- **Test:** `PermissionRequest`/`Bash` clogs the Test Rig, and the following `PostToolUse`/`Bash` clears it.
- **Test:** The layout puts specialist *n* at `(16, 16+4n)`, and every belt segment is horizontal or vertical.

### REQ-04: Overview and inspector
- **Overview window:** a list of Factories with repo name, active session/agent count, and a status badge. `CLOGGED` beats `RUNNING`, which beats `IDLE`. Clicking a Factory opens its Factory view.
- **Inspector:** a 320pt trailing panel that opens when a facility is clicked (hit-test tile rects in the Canvas). It has 3 tabs:
  - `Live Log`: the log lines.
  - `I/O`: the last `tool_input` as pretty JSON.
  - `Result`: the last `tool_response`, or `—`.
- **Simulator Mode:** a toolbar toggle that replays a scripted event sequence through the **same store entry point** the server uses. It must cover reads, edits, bash, 2 subagents, a permission clog, and a stop.
- **Test:** A unit test runs the simulator script against the store and asserts the final state. A manual check confirms that clicking a facility in Simulator Mode shows lines arriving live.

### REQ-05: Dock badge
- Set `NSApp.dockTile.badgeLabel` to the **clogged** count when it is above 0, and to `nil` otherwise. The badge is red by default, so the badge means "needs you". There is no custom `NSView` tile.
- Clicking the Dock icon brings back the Overview window (standard `applicationShouldHandleReopen`).
- **Test:** Run Simulator Mode until it clogs, check that the badge shows `1`, then check that it clears after the `PostToolUse`.

### REQ-06: Notifications and jump to app
- Request notification authorization on first launch. Post `"<Repo> — <Facility> needs approval"` on `PermissionRequest` and `"<Repo> — finished"` on `Stop`. Put the session ID in `userInfo`.
- **Host app detection:** the hook config sends header `X-Host-Bundle: $__CFBundleIdentifier`. macOS sets that variable in processes launched from Terminal, iTerm2, VS Code, and so on. Store it on the session. Check against the docs that HTTP hooks interpolate env vars in headers. If they don't, drop detection and disable the jump button.
- **Jump to App:** in the Inspector and on a notification click, call `NSRunningApplication.runningApplications(withBundleIdentifier:).first?.activate()`. If the bundle is unknown or not running, the button is disabled. It must never crash.
- **Test:** A unit test checks that the bundle-ID lookup returns `nil` for `com.example.notrunning` without crashing. A manual check confirms that clicking a notification activates the terminal.

### Hooks config: `claude-hooks-snippet.json`
Ship a ready-to-merge block for `~/.claude/settings.json`. It registers an HTTP hook (`"type": "http"`, `"url": "http://127.0.0.1:48912/events"`, header `X-Host-Bundle`) for each event in the table above, with a short timeout (≤ 2 s). **Test:** while the app is **not** running, a Claude Code session still works normally. A refused connection must not block Claude Code.

---

## PART 3: PHASES

Run `swift build && swift test` after every phase and paste the results before moving on.

1. **Core:** `Package.swift`, `FactoryCore` (HTTP server, git resolver, store, layout math, simulator script), and passing tests for REQ-01, REQ-02, REQ-03, and the REQ-04 simulator test.
2. **UI:** the Overview, the Factory `Canvas` (grid, facilities, H–V–H belts, animation, clog visuals), the Inspector, and the Simulator toggle (REQ-04).
3. **macOS integration:** `scripts/bundle.sh`, the Dock badge, notifications, Jump to App, `claude-hooks-snippet.json`, and a README section on install and hooking up Claude Code (REQ-05, REQ-06).

Start by proposing the file list and the Phase 1 plan, then implement Phase 1.

---

## Deliberately cut (add when asked)
- **Floating HUD `NSPanel` on Dock click:** this duplicates the Overview. Add it when the Overview proves too slow to reach.
- **Custom Dock tile view with running count:** the badge covers "needs attention". Add it if the running count matters at a glance.
- **Hard-coded host app list** (Claude Desktop, VS Code, iTerm2): replaced by `__CFBundleIdentifier`, which works for any host.
- **Infinite canvas:** the layout is bounded, so pan and zoom over its bounding box is enough.
- **`TaskCreated` / `TaskCompleted` events:** these exist, but they track the task list, not subagents. Subagents use `SubagentStart`.
