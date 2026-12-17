import Foundation
import Network

/// Minimal HTTP/1.1 receiver for Claude Code HTTP hooks. Answers `200 {}` first, then hands the event on.
/// It never returns a decision, so it can't change what Claude Code does.
public final class HookServer: @unchecked Sendable {
    public typealias Handler = @Sendable (_ event: HookEvent, _ hostBundle: String?) -> Void
    public static let defaultPort: UInt16 = 48912
    static let maxBody = 1 << 20

    private let listener: NWListener
    private let queue = DispatchQueue(label: "hook-server")
    private let handler: Handler

    /// Binds to 127.0.0.1 only. Pass port 0 for an ephemeral port (tests).
    public init(port: UInt16 = defaultPort, handler: @escaping Handler) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        self.handler = handler
    }

    /// Starts listening and returns the bound port once ready.
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            nonisolated(unsafe) var pending: CheckedContinuation<UInt16, Error>? = cont  // only touched on `queue`
            listener.stateUpdateHandler = { [self] state in
                switch state {
                case .ready: pending?.resume(returning: listener.port?.rawValue ?? 0); pending = nil
                case .failed(let e): pending?.resume(throwing: e); pending = nil
                default: break
                }
            }
            listener.newConnectionHandler = { [self] c in
                c.start(queue: queue)
                receive(c, Data())
            }
            listener.start(queue: queue)
        }
    }

    public func stop() { listener.cancel() }

    private func receive(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, done, error in
            var buf = buffer
            if let data { buf.append(data) }
            switch Self.parse(buf) {
            case .incomplete:
                if done || error != nil { c.cancel() } else { receive(c, buf) }
            case .bad: respond(c, 400)
            case .tooLarge: respond(c, 413)
            case let .request(method, path, headers, body):
                guard method == "POST", path.split(separator: "?").first == "/events" else { return respond(c, 404) }
                // Browsers always send Origin on a POST and can't send JSON cross-origin without a preflight
                // we never answer, so this shuts out web pages (and DNS rebinding) without a shared secret.
                guard headers["origin"] == nil,
                      headers["host"].map({ $0.hasPrefix("127.0.0.1:") || $0.hasPrefix("localhost:") }) ?? false
                else { return respond(c, 403) }
                guard headers["content-type"]?.lowercased().hasPrefix("application/json") == true else { return respond(c, 415) }
                guard let event = HookEvent(json: body) else { return respond(c, 400) }
                respond(c, 200)
                let host = headers["x-host-bundle"].flatMap { $0.isEmpty ? nil : $0 }
                handler(event, host)
            }
        }
    }

    private func respond(_ c: NWConnection, _ code: Int) {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 413: "Payload Too Large",
                      415: "Unsupported Media Type"][code] ?? ""
        let text = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
        c.send(content: Data(text.utf8), completion: .contentProcessed { _ in c.cancel() })
    }

    enum Parsed: Equatable {
        case incomplete, bad, tooLarge
        case request(method: String, path: String, headers: [String: String], body: Data)
    }

    static func parse(_ buf: Data) -> Parsed {
        guard let end = buf.firstRange(of: Data("\r\n\r\n".utf8)) else {
            return buf.count > 16_384 ? .tooLarge : .incomplete
        }
        let lines = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return .bad }
        guard length <= maxBody else { return .tooLarge }
        let body = buf[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        return .request(method: String(start[0]), path: String(start[1]), headers: headers, body: Data(body.prefix(length)))
    }
}
