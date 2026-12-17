import AppKit
import CryptoKit
import Foundation

/// Release checks for the in-app updater. The download/swap lives in the app; everything that decides trust is here.
public enum Update {
    public static let repo = "blackfenzer/ai-industry"
    /// Raw Ed25519 public key. The private half is the `UPDATE_SIGNING_KEY` repo secret. Never change it:
    /// installed apps trust only this key. See docs/RELEASE.md.
    public static let publicKey = Data(hex: "51ef2aa6f90ee4e3b86ce39fbaf162b1400b14ce9c2c19897114ddbd99af11c8")

    public static func asset(_ version: String, _ suffix: String) -> String { "AI-Industry-\(version)-\(suffix)" }

    /// Numeric dotted-version comparison; anything unparsable is never newer.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let p = s.split(separator: ".").map { Int($0) }
            return p.isEmpty || p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard var a = parts(candidate), var b = parts(current) else { return false }
        let n = max(a.count, b.count)
        a += Array(repeating: 0, count: n - a.count)
        b += Array(repeating: 0, count: n - b.count)
        return b.lexicographicallyPrecedes(a)
    }

    public static func verify(_ message: Data, signature: Data, publicKey: Data = publicKey) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: message)
    }

    /// Parses the signed list: first line `AI Industry <version>`, then `<sha256>  <file>` per asset.
    /// Returns nil if the header names another version (blocks replaying an older signed list).
    public static func checksums(_ text: String, version: String) -> [String: String]? {
        let lines = text.split(separator: "\n").map(String.init)
        guard lines.first == "AI Industry \(version)" else { return nil }
        var out: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            out[parts[1].trimmingCharacters(in: .whitespaces)] = String(parts[0]).lowercased()
        }
        return out
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The running app to bring forward for a session, if its host is known and open.
    public static func runningApp(_ bundleID: String?) -> NSRunningApplication? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }
}

extension Data {
    init(hex: String) {
        let chars = Array(hex.utf8)
        self.init(stride(from: 0, to: chars.count - 1, by: 2).compactMap {
            UInt8(String(decoding: chars[$0...$0 + 1], as: UTF8.self), radix: 16)
        })
    }
}
