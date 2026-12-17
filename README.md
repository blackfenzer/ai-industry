# AI Industry

A native macOS app that watches live Claude Code sessions and draws each repo as a 2D top-down factory floor:
- **Stations** for tool calls: the Scanner (reads and searches), the Fabricator (edits), and the Test Rig (Bash).
- **Specialists** for subagents.
- **Belts** that animate as work flows.
- **Hazard stripes** when Claude is waiting for your approval.

![Factory floor mid-run, with the Test Rig clogged on a permission request](docs/images/factory.png)

It only observes. The app answers every hook with `200 {}` and never approves, denies, or changes anything.

## Install

You need macOS 14+ on Apple Silicon.

```sh
curl -fsSL https://raw.githubusercontent.com/blackfenzer/ai-industry/main/scripts/install.sh | sh
```

You can also download `AI-Industry-<version>-macos-arm64.zip` from [Releases](https://github.com/blackfenzer/ai-industry/releases) and move the app to Applications. The app isn't notarized, so a browser download gets a Gatekeeper warning: right-click the app and choose **Open** the first time.

**Updates:** the app checks on launch and from **AI Industry → Check for Updates…**. It installs only a build signed with the project's release key. Running the install command again also updates.

## Hook it up to Claude Code

Merge [`claude-hooks-snippet.json`](claude-hooks-snippet.json) into `~/.claude/settings.json`. If you already have a `hooks` key, add these events to it.

What the snippet does:
- Each event POSTs to `http://127.0.0.1:48912/events` with a 2 s timeout.
- It sends the host app's bundle ID (`$__CFBundleIdentifier`), so notifications can jump back to your terminal or editor.
- If the app isn't running, Claude Code carries on as normal.

Sessions in the same git repo, worktrees included, share one factory. Directories that aren't git repos each get their own.

Press **Simulator** in the toolbar to see a scripted run without Claude Code.

## Develop

```sh
swift test            # core engine: server, git grouping, store, layout, updater trust
swift run AIIndustry  # run without a bundle (no notifications or updates)
scripts/bundle.sh     # build/AI Industry.app + release ZIP
```

The project has no dependencies and builds with Command Line Tools alone, without Xcode. The folders are:
- `Sources/FactoryCore`: logic and tests, with no UI.
- `Sources/AIIndustry`: the SwiftUI/AppKit app.
- `docs/`: the [spec](docs/SPEC.md) and the [release checklist](docs/RELEASE.md).

## Release

Bump `VERSION`, then merge to `main`. Push a `vX.Y.Z` tag, and the workflow builds, tests, signs, and opens a draft release. Publish the draft to ship it. The full steps are in [docs/RELEASE.md](docs/RELEASE.md).
