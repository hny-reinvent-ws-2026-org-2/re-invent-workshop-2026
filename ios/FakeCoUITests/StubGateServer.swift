import Foundation
import Network

/// A small HTTP server on 127.0.0.1 that plays the web pod with a demo gate, for the UI tests (no real server, no real
/// credentials). The app under test is pointed at it with the launch argument `-fakeco.server_url`.
///
/// - `POST /gate/login`: user `demo` with password `open-sesame` gets a token; user `locked` gets 429; anything else 401.
/// - `/api/...`: with `gated`, 401 `gate_required` unless `X-Gate-Token` is a token the server gave and has not revoked.
///   `GET /api/personas`, `POST /api/login` and `GET /api/me` answer; other GETs answer `[]`.
/// - `/otlp/...`: 200, so the app's telemetry has somewhere to go.
final class StubGateServer: @unchecked Sendable {
    struct Seen {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    static let user = "demo"
    static let password = "open-sesame"

    private let gated: Bool
    private let listener: NWListener
    private let queue = DispatchQueue(label: "StubGateServer")
    private let lock = NSLock()
    private var valid: Set<String> = []
    private var issued = 0
    private var log: [Seen] = []

    /// `http://127.0.0.1:<port>`, once `start` has returned.
    private(set) var url = ""

    init(gated: Bool = true) throws {
        self.gated = gated
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] in self?.serve($0) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port else { throw URLError(.cannotConnectToHost) }
        url = "http://127.0.0.1:\(port.rawValue)"
    }

    func stop() { listener.cancel() }

    /// Every token given so far stops working: the gate user was removed or got a new password.
    func revokeTokens() { lock.withLock { valid = [] } }

    var requests: [Seen] { lock.withLock { log } }

    func requests(_ method: String, _ path: String) -> [Seen] { requests.filter { $0.method == method && $0.path == path } }

    // MARK: HTTP

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                let (status, body) = self.answer(request)
                let head = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            } else if done || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer)
            }
        }
    }

    /// A complete request (head and the whole body), or nil while more bytes are due.
    private static func parse(_ data: Data) -> Seen? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let body = data[end.upperBound...]
        guard body.count >= (Int(headers["content-length"] ?? "") ?? 0) else { return nil }
        let path = String(start[1]).components(separatedBy: "?")[0]
        return Seen(method: String(start[0]), path: path, headers: headers, body: Data(body))
    }

    private func answer(_ request: Seen) -> (Int, String) {
        lock.withLock { log.append(request) }
        if request.path == "/gate/login" { return login(request) }
        if request.path.hasPrefix("/otlp/") { return (200, "") }
        guard request.path.hasPrefix("/api/") else { return (404, "{}") }
        if gated {
            let token = request.headers["x-gate-token"] ?? ""
            if !lock.withLock({ valid.contains(token) }) {
                return (401, #"{"error":{"code":"gate_required","message":"Sign in to the demo first (POST /gate/login)."}}"#)
            }
        }
        switch (request.method, request.path) {
        case ("GET", "/api/config"): return (200, #"{"service_name":"concierge-api","version":"stub","otlp_path":"/otlp","environment":"test"}"#)
        case ("GET", "/api/personas"): return (200, #"{"customers":[\#(Self.dana)],"staff":[\#(Self.kai)]}"#)
        case ("POST", "/api/login"):
            let wantsKai = String(decoding: request.body, as: UTF8.self).contains("OPS-kai")
            return (200, #"{"token":"person-token","user":\#(wantsKai ? Self.kai : Self.dana)}"#)
        case ("GET", "/api/me"): return (200, Self.kai)
        default: return (200, "[]")
        }
    }

    private func login(_ request: Seen) -> (Int, String) {
        let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: String] ?? [:]
        let name = json["username"] ?? ""
        if name == "locked" {
            return (429, #"{"error":{"code":"gate_login_failed","message":"Too many wrong passwords. Wait a minute."}}"#)
        }
        guard name == Self.user, json["password"] == Self.password else {
            return (401, #"{"error":{"code":"gate_login_failed","message":"Wrong username or password."}}"#)
        }
        let token = lock.withLock { () -> String in
            issued += 1
            let t = "stub-gate-token-\(issued)"
            valid.insert(t)
            return t
        }
        return (200, #"{"token":"\#(token)","expires_at":4102444800,"username":"\#(name)"}"#)
    }

    private static let dana = #"{"id":"CUS-0001","role":"customer","name":"Dana Ruiz","email":"dana.ruiz@example.com","note":"12 holdings"}"#
    private static let kai = #"{"id":"OPS-kai","role":"operations","name":"Kai Jensen","email":"","note":"Operations"}"#
}
