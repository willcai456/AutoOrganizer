import Foundation
import Network

/// What the web dashboard can see and do. The app implements this with the same engine and
/// job lock as the native window, so both always show the same state.
public protocol DashboardBackend: Sendable {
    func snapshot() async -> DashboardSnapshot
    /// Returns nil when started, or a message (e.g. another check is running).
    func startScan() async -> String?
    func startQuark() async -> String?
    func resolve(id: String, name: String, destination: String) async -> String?
    func dismiss(id: String) async -> String?
    /// Override one Quark row: download it on the next check (`download` true) or never download it.
    func quarkChoice(name: String, download: Bool) async -> String?
}

public extension DashboardBackend {
    func quarkChoice(name: String, download: Bool) async -> String? { "Not supported." }
}

/// Minimal HTTP/1.1 server for the family dashboard. No login, by design: it is meant for the
/// home network and Tailscale only. Each request is answered and the connection closed.
public final class WebServer: @unchecked Sendable {
    let backend: DashboardBackend
    let queue = DispatchQueue(label: "web-dashboard")
    private var listener: NWListener?
    public private(set) var port: UInt16 = 0

    public init(backend: DashboardBackend) { self.backend = backend }

    public func start(port: UInt16) throws {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
        let ready = DispatchSemaphore(value: 0)
        var failure: Error?
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let e): failure = e; ready.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        l.start(queue: queue)
        if ready.wait(timeout: .now() + 5) == .timedOut { l.cancel(); throw URLError(.cannotConnectToHost) }
        if let failure { l.cancel(); throw failure }
        listener = l
        self.port = l.port?.rawValue ?? port
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: Connection handling

    private func handle(_ c: NWConnection) {
        c.start(queue: queue)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = HTTPRequest(parsing: buf) {
                Task {
                    let resp = await self.route(req)
                    c.send(content: resp.serialized(), completion: .contentProcessed { _ in c.cancel() })
                }
            } else if done || error != nil || buf.count > 2_000_000 {
                c.cancel()
            } else {
                self.receive(c, buffer: buf)
            }
        }
    }

    // MARK: Routing

    func route(_ req: HTTPRequest) async -> HTTPResponse {
        switch (req.method, req.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            return HTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(DashboardPage.html.utf8))
        case ("GET", "/api/state"):
            return .json(await backend.snapshot())
        case ("POST", "/api/scan"):
            return .result(await backend.startScan())
        case ("POST", "/api/quark"):
            return .result(await backend.startQuark())
        case ("POST", "/api/resolve"):
            guard let body = req.jsonBody, let id = body["id"] as? String, let name = body["name"] as? String,
                  let dest = body["destination"] as? String else { return .error(400, "Missing id, name or destination.") }
            return .result(await backend.resolve(id: id, name: name, destination: dest), conflictStatus: 400)
        case ("POST", "/api/dismiss"):
            guard let id = req.jsonBody?["id"] as? String else { return .error(400, "Missing id.") }
            return .result(await backend.dismiss(id: id), conflictStatus: 400)
        case ("POST", "/api/quark/choice"):
            guard let body = req.jsonBody, let name = body["name"] as? String, let download = body["download"] as? Bool
            else { return .error(400, "Missing name or download.") }
            return .result(await backend.quarkChoice(name: name, download: download), conflictStatus: 400)
        case ("GET", _), ("POST", _):
            return .error(404, "Not found.")
        default:
            return .error(405, "Method not allowed.")
        }
    }
}

struct HTTPRequest {
    var method: String
    var path: String
    var body: Data

    /// Returns nil until the headers and the full Content-Length body have arrived.
    init?(parsing data: Data) {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        method = String(parts[0]).uppercased()
        path = String(parts[1].split(separator: "?").first ?? "/")
        var length = 0
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[0].lowercased() == "content-length" { length = Int(kv[1]) ?? 0 }
        }
        let bodyStart = headerEnd.upperBound
        guard data.count - bodyStart >= length else { return nil }
        body = data[bodyStart..<(bodyStart + length)]
    }

    var jsonBody: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}

struct HTTPResponse {
    var status: Int
    var contentType: String
    var body: Data

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: (try? encoder.encode(value)) ?? Data("{}".utf8))
    }

    static func error(_ status: Int, _ message: String) -> HTTPResponse { json(["error": message], status: status) }

    /// nil → ok; message → 409 (busy) or the given status.
    static func result(_ message: String?, conflictStatus: Int = 409) -> HTTPResponse {
        message.map { error(conflictStatus, $0) } ?? json(["ok": true])
    }

    func serialized() -> Data {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed", 409: "Conflict"][status] ?? "OK"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
