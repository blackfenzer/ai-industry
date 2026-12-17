# Living factory floor: design

## Intent
The floor should read like a working factory HUD, not a flowchart. You should be able to tell at a glance which chat or subagent is doing what, and the floor should feel powered on even when idle. Reference: a top-down factory game HUD with textured machines, socket blocks, crate-carrying belts, and one production row per input bus.

## Goals
1. **One row per chat and per subagent.** A main bus on the left feeds every row. Each row has an unloader and its own Scanner, Fabricator and Test Rig.
2. **Buildings that look machined:**
   - beveled panel;
   - corner brackets in the status color;
   - notched side rails;
   - protruding socket blocks for ports;
   - a round item badge;
   - the existing title, action and status strips.
3. **Crates on belts:**
   - `PreToolUse` sends a crate with a short trail from the PAC, down the bus, into the row, to its station.
   - `PostToolUse` sends a crate from the station to the Stash.
   - Each port it passes flashes for 250 ms.
4. **Per-machine motion while active:**
   - Scanner: a scan line sweeping top to bottom.
   - Fabricator: diagonal stripes scrolling in the status strip.
   - Test Rig: a 3-bar equalizer and a blinking cursor.
   - PAC: a 3 s breathing LED, always on.
5. **Effects:**
   - **Spawn lock-in (300 ms):** brackets snap inward, the fill fades in, and the row's belt draws itself out.
   - **Stash intake:** a cyan top-bar flash and a floating `+1` when a result crate arrives.
   - **Clog:** an expanding red radar ring behind the blocked building, with the upstream chevrons frozen red.

## Non-goals
- No game art, assets or names beyond what's already in the spec. Every texture is drawn in code.
- No 3D or isometric view, no sound, no dragging buildings, no persistence.

## Anti-goals (a failure even if it works)
- It still reads as boxes and arrows.
- Frame time leaves the 120 Hz budget, or the floor redraws at display rate when nothing moves.
- Animations keep their own state, so they drift or stick after a missed frame.
- You can't tell which chat a packet belongs to.

## Constraints
- **Rule 1.6** (performance):
  - Grid, static and motion layers.
  - Motion is computed only from `timeline.date` and event timestamps.
  - `git` and JSON stay off the main thread.
- Builds with Command Line Tools. `--snapshot` and `--bench` keep working.
- Colors come from the palette in §1.5. Accent brackets use the status color.

## Approaches
| | Approach | Trade-off |
|---|---|---|
| **Chosen** | Extend the Canvas renderer. Textures go in the static layer (redrawn per event) and effects in the motion layer (time curves). | Smallest change, keeps the measured layering and the tools. Effects are hand-written curves. |
| | Rewrite the floor in SpriteKit | Built-in particles and actions, but a rewrite. Loses the snapshot and bench tools, and animations become stateful. |
| | Metal shaders | Far more work than a few dozen buildings need. |

You picked Canvas.

## Decided
**Layout** (tiles, 1 tile = 32 pt, top-left origins):
- PAC: 4×3 at (1, 1).
- Bus: a vertical lane at x = 2.5, running from the PAC's bottom edge down to the last row's centerline. A 1×1 junction tile sits at each row tee.
- Row *r* top is y = 5 + 4r and its centerline is y + 1.5:
  - unloader: 2×3 at x = 4;
  - Scanner: 4×3 at x = 8;
  - Fabricator: 4×3 at x = 13;
  - Test Rig: 4×3 at x = 18.
- Row belts are a chain: bus → unloader → Scanner → Fabricator → Test Rig → collector. A crate is hidden while it passes under a building.
- Collector: a vertical lane at x = 23.5 that merges every row up into the Stash.
- Stash: 3×3 at (25, 5).
- Floor size: 30 × (6 + 4n) tiles.

**Row order and lifecycle:**
- A chat row comes first; its subagent rows follow directly below it, in spawn order.
- A chat row is removed on `SessionEnd`, along with its subagent rows.
- A subagent row stays after `SubagentStop`, dimmed and cyan.

**Routing:**
- Every event resolves to a row: `agent_id` if set, otherwise `session_id`.
- In that row, tools map to stations as today. Unmapped tools log on the row's unloader.
- The anti-spam rule is now per row.

**Model changes:**
- A factory holds `lines: [Line]`. A line has an id, kind (chat or agent), label, unloader facility, 3 stations, and `spawnedAt`.
- New timestamps drive the effects: `Facility.lastPacket` (exists) and `Facility.lastResultAt`.
- The factory gets a `delivered` count.

**Effect timing** (all stateless functions of `now`):

| Effect | Trigger | Timing |
|---|---|---|
| Inbound crate | `lastPacket` | 1.0 s along its full path |
| Outbound crate | `lastResultAt` | 1.0 s from the station to the Stash |
| Stash `+1` | `lastResultAt` + 1.0 s | 0.8 s float of 20 pt, flash 250 ms |
| Spawn | `spawnedAt` | 300 ms; the motion layer draws a fading floor-colored cover and the converging brackets over the new row |
| Clog ring | while clogged | 1.6 s loop |
| Port flash | crate's path distance to each port | 250 ms |

**Frame rate:** idle no longer pauses. The timeline drops to 15 fps (`.animation(minimumInterval: 1/15)`) so the PAC heartbeat keeps breathing, and runs at display rate whenever anything moves.

**Tests:**
- Layout: rows sit at the stated tiles, no belt segment crosses a building, every segment is orthogonal.
- Store: 1 chat with 2 subagents gives 3 lines; 10 edits pulse one Fabricator with 10 logs; an MCP tool creates nothing; `SessionEnd` removes the chat and its subagent lines.
- Crate path: it starts at the PAC and ends at the target station's input.
- Bench: the motion layer stays under 1 ms CPU per frame with 10 rows active.

## Left to the builder
- Exact texture details (bevel widths, notch spacing, bracket length), within the palette.
- SF Symbol choice for each badge, and easing curves.
- How the inspector shows an unloader: the same 3 tabs, with the row's log.
