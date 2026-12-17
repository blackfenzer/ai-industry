import Foundation

/// Maps a session's `cwd` to its factory: the git common dir (shared by all worktrees), or the cwd itself.
/// Thread-safe so the hook server can run `git` on its own queue, never on the main thread.
public final class GitRoot: @unchecked Sendable {
    public typealias Identity = (id: String, name: String)
    private var cache: [String: Identity] = [:]
    private let lock = NSLock()

    public init() {}

    public func identity(for cwd: String?) -> Identity {
        guard let cwd, !cwd.isEmpty else { return ("unknown", "unknown") }
        if let hit = lock.withLock({ cache[cwd] }) { return hit }
        let result: (id: String, name: String)
        if let common = Self.commonDir(cwd) {
            let url = URL(fileURLWithPath: common)
            // `<repo>/.git` names the repo; a bare repo names itself.
            let name = url.lastPathComponent == ".git" ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent
            result = (common, name)
        } else {
            result = (cwd, (cwd as NSString).lastPathComponent)
        }
        lock.withLock { cache[cwd] = result }
        return result
    }

    // Blocks the calling thread for one `git` run per new cwd; callers keep it off the main thread.
    static func commonDir(_ cwd: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
