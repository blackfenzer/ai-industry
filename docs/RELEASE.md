# Release checklist

AI Industry is a macOS 14+ Apple Silicon app. It watches Claude Code through HTTP hooks and draws each repo as a factory floor. It only observes: the hook server always answers `200 {}` and never returns a decision. There is no persistence, and quitting the app clears its state.

## GitHub workflows

Two workflows live in `.github/workflows`. The actions are pinned by commit.

| Workflow | Runs on | What it does | Output |
| --- | --- | --- | --- |
| `ci.yml` (CI) | pull requests, pushes to `main`, manual | `macos-15`: `swift test`, then `scripts/bundle.sh` | Unsigned ZIP artifact `AI-Industry-macos-arm64-<sha>`, kept 14 days |
| `release.yml` (Release) | pushing a `v*` tag | Checks the tag matches `VERSION`, runs `swift test`, packages, signs the checksum list, verifies that signature against the key compiled into the app, then creates a **draft** release | 3 release assets (below) |

There is no Intel or Linux build.

### Release assets

For version `X.Y.Z`, the release holds these files:
- `AI-Industry-X.Y.Z-macos-arm64.zip`
- `AI-Industry-X.Y.Z-checksums.txt`
- `AI-Industry-X.Y.Z-checksums.txt.sig`

Installed apps and `scripts/install.sh` look for exactly these names (`Update.asset` in `Sources/FactoryCore/Update.swift`). The ZIP must hold `AI Industry.app` at its top level. **Renaming any of them breaks one-click updates for everyone already installed.**

### How the in-app update finds a release

On launch, and from **AI Industry → Check for Updates…**, the app does the following:
1. It follows the redirect of `https://github.com/blackfenzer/ai-industry/releases/latest` to read the newest tag, and compares that with its own `CFBundleShortVersionString`.
2. It downloads the checksum list and its `.sig`, then checks the Ed25519 signature against `Update.publicKey`.
3. It confirms that the list's first line is `AI Industry <that version>`. This stops an older signed list from being replayed.
4. It downloads the ZIP and installs it only if the ZIP's SHA-256 matches the signed list.
5. It unpacks next to the installed app, swaps the bundle with `replaceItemAt`, and relaunches. If anything fails, the old app stays.

Drafts and pre-releases are never `latest`. **Installed apps see nothing until you publish the draft.**

### Cutting a release

1. Bump `VERSION`, and move the `Unreleased` notes in `CHANGELOG.md` under the new version.
2. Merge to `main` through a pull request, so CI tests the exact commit you'll tag.
3. Tag that commit and push the tag. The release takes about 5 minutes.
   ```sh
   git tag -a vX.Y.Z -m "AI Industry X.Y.Z" && git push origin vX.Y.Z
   ```
4. When the workflow is green, check the release (commands below), edit the notes, and publish the draft.

If the release job fails, the draft might not exist yet. Delete any partial draft (`gh release delete vX.Y.Z -y`) and re-run the job from the Actions page. A tag must never be moved once its release is published.

### Checking a release

Run this in an empty scratch folder, with `<repo>` as the checkout path. It works on a draft too.

```sh
v=X.Y.Z
hex=$(grep -o '[0-9a-f]\{64\}' <repo>/Sources/FactoryCore/Update.swift | head -1)
echo "302a300506032b6570032100$hex" | xxd -r -p > pub.der
gh release download v$v -R blackfenzer/ai-industry
openssl pkeyutl -verify -pubin -keyform DER -inkey pub.der -rawin -in AI-Industry-$v-checksums.txt -sigfile AI-Industry-$v-checksums.txt.sig
shasum -a 256 -c <(tail -n +2 AI-Industry-$v-checksums.txt)
```

After publishing, check that `latest` points at the new tag:

```sh
curl -sI https://github.com/blackfenzer/ai-industry/releases/latest | grep -i '^location'   # must end in /tag/vX.Y.Z
```

macOS's `/usr/bin/openssl` is LibreSSL and may not support Ed25519 `-rawin`. If so, use Homebrew's: `$(brew --prefix openssl@3)/bin/openssl`.

## Update signing

- **Private key:** the repository secret `UPDATE_SIGNING_KEY` holds the whole PEM. The maintainer's copy is kept outside the repo, readable only by them, at `~/.config/ai-industry/update-signing-key.pem` (mode 600). To set the secret:
  ```sh
  gh secret set UPDATE_SIGNING_KEY -R blackfenzer/ai-industry < ~/.config/ai-industry/update-signing-key.pem
  ```
- **Public key:** `Update.publicKey` in `Sources/FactoryCore/Update.swift`. To print it from the private key:
  ```sh
  openssl pkey -in <key> -pubout -outform DER | tail -c 32 | xxd -p -c 32
  ```
- **Without the secret,** the release job fails, which is deliberate: an unsigned release would install nowhere.
- **Never change the key.** Apps already installed trust only this one. If the key is lost, users must reinstall with `scripts/install.sh`.

## Install paths

- **One-line install or update:**
  ```sh
  curl -fsSL https://raw.githubusercontent.com/blackfenzer/ai-industry/main/scripts/install.sh | sh
  ```
  It downloads the latest ZIP and checks that the checksum list names that version. If OpenSSL 3+ is on `PATH` or installed by Homebrew, it also verifies the Ed25519 signature; macOS's own LibreSSL can't, so without OpenSSL 3 it relies on TLS and the checksum, and says so. It then checks the ZIP's SHA-256 and installs to `/Applications`, or to `~/Applications` if that isn't writable.
- **Manual:** download the ZIP from the release page, unzip it, and move `AI Industry.app` to Applications.

## Automated validation

Run these from the repository root:

```sh
swift test
scripts/bundle.sh
.build/debug/AIIndustry --snapshot /tmp/factory.png   # renders the simulator mid-run, no window needed
.build/release/AIIndustry --bench                     # motion-layer CPU per frame vs the display's frame budget
```

`swift test` covers the following. CI runs the first two commands on every pull request and on every push to `main`.
- **REQ-01:** the HTTP server and parser.
- **REQ-02:** the git worktree grouping, using real `git`.
- **REQ-03:** stations vs. specialists, clogging, and belt geometry.
- **REQ-04:** the simulator.
- **REQ-06:** the bundle-ID lookup.
- **Updater trust:** signature, version binding, and version compare.

The project builds with Command Line Tools only, with no Xcode needed. On SDKs where `@State` is a macro (its plugin ships with Xcode), views use `ViewState`, a typealias for the same property wrapper.

## Manual checks before publishing

Record the macOS version, the build revision, and the result of each check.

1. Install from the ZIP and launch. The Overview opens and the hook server has no error at the bottom of the sidebar.
2. Run **Simulator**, then check each of these:
   - Belts animate and a packet rides into each station.
   - The Test Rig goes CLOGGED with hazard stripes, and the Dock badge shows `1` and a notification appears.
   - After about 3 s it clears and the badge goes away.
   - The run ends IDLE with both specialists COMPLETE.
   - Clicking any facility opens the inspector, where Live Log, I/O, and Result all update.
3. Merge `claude-hooks-snippet.json` into `~/.claude/settings.json`. Then run a Claude Code session in a repo, and in a worktree of the same repo. Both should appear as one factory.
4. Trigger a permission prompt and click the notification. The terminal (or VS Code, etc.) should come to the front.
5. Quit the app and use Claude Code normally. Nothing should block, because a refused connection is a non-blocking hook error.
6. After publishing, run an older installed build and use **Check for Updates…**. It should install and relaunch on the new version.

## Known gaps

- The app isn't code-signed with a Developer ID or notarized:
  - Downloaded in a browser, Gatekeeper warns on first open. Right-click the app and choose **Open**, or use **System Settings → Privacy & Security → Open Anyway**.
  - Installs through `install.sh` and the in-app updater don't get a quarantine flag, so there's no prompt.
  - The Ed25519 signature protects only the update path.
- The jump to the host app depends on `__CFBundleIdentifier` being set in the shell that runs Claude Code. Terminal, iTerm2, and VS Code set it. When it's missing, the jump button is disabled.
- A `Stop` from one session idles the whole factory, even if another session in the same repo is still busy.
- Actions are pinned by commit: `checkout` is v7.0.1 and `upload-artifact` is v7.0.2. Bump both together when GitHub retires a runtime.
- The hook server has no shared secret. To keep out web pages, including DNS rebinding, it accepts only requests that meet all of these:
  - no `Origin` header;
  - a `Host` of `127.0.0.1` or `localhost`;
  - a JSON `Content-Type`.

  Any local process can still post events. That's harmless: the app only draws and notifies.
