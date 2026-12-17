import AppKit
import FactoryCore

/// One-click updates from GitHub releases. Installs only a ZIP whose SHA-256 is in a checksum list
/// signed with the release key (`Update.publicKey`); anything else is refused.
@MainActor
final class Updater {
    private var busy = false

    private var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    func check(userInitiated: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await run(userInitiated: userInitiated)
            } catch {
                if userInitiated { alert("Update failed", error.localizedDescription) }
            }
        }
    }

    private func run(userInitiated: Bool) async throws {
        // /releases/latest redirects to /releases/tag/vX.Y.Z; drafts and pre-releases never count.
        var request = URLRequest(url: URL(string: "https://github.com/\(Update.repo)/releases/latest")!)
        request.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: request)
        let tag = response.url?.lastPathComponent ?? ""
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : ""
        guard Update.isNewer(version, than: current) else {
            if userInitiated { alert("You're up to date", "AI Industry \(current) is the latest version.") }
            return
        }
        guard confirm("AI Industry \(version) is available", "You have \(current). Download, install and relaunch now?") else { return }

        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { throw UpdateError("Updates only work from the installed AI Industry.app.") }

        let base = URL(string: "https://github.com/\(Update.repo)/releases/download/\(tag)/")!
        let sums = try await fetch(base.appendingPathComponent(Update.asset(version, "checksums.txt")))
        let signature = try await fetch(base.appendingPathComponent(Update.asset(version, "checksums.txt.sig")))
        guard Update.verify(sums, signature: signature) else { throw UpdateError("The release signature is invalid.") }

        let zipName = Update.asset(version, "macos-arm64.zip")
        guard let expected = Update.checksums(String(decoding: sums, as: UTF8.self), version: version)?[zipName] else {
            throw UpdateError("The signed checksum list doesn't include \(zipName).")
        }
        let zip = try await fetch(base.appendingPathComponent(zipName))
        guard Update.sha256(zip) == expected else { throw UpdateError("The download doesn't match its signed checksum.") }

        // Unpack next to the installed app (same volume), then swap atomically. On failure the old app stays.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: app, create: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let zipURL = work.appendingPathComponent(zipName)
        try zip.write(to: zipURL)
        try shell("/usr/bin/ditto", "-x", "-k", zipURL.path, work.path)
        let fresh = work.appendingPathComponent("AI Industry.app")
        guard FileManager.default.fileExists(atPath: fresh.path) else { throw UpdateError("The ZIP has no AI Industry.app.") }
        _ = try FileManager.default.replaceItemAt(app, withItemAt: fresh)

        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try relaunch.run()
        NSApp.terminate(nil)
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("Couldn't download \(url.lastPathComponent).")
        }
        return data
    }

    private func shell(_ tool: String, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError("\(tool) failed (\(p.terminationStatus)).") }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate()
        a.runModal()
    }

    private func confirm(_ title: String, _ text: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Install")
        a.addButton(withTitle: "Later")
        NSApp.activate()
        return a.runModal() == .alertFirstButtonReturn
    }
}

private struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
