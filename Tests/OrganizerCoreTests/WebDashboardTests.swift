import Foundation
import Testing
@testable import OrganizerCore
@testable import WebDashboard

final class FakeBackend: DashboardBackend, @unchecked Sendable {
    var resolved: [(String, String, String)] = []
    var busy = false

    func snapshot() async -> DashboardSnapshot {
        let item = QueueItem(id: "abc", name: "黑色骑手 (2008)", path: "/x/黑色骑手 (2008)", paths: [], sources: ["quark"], size: 10,
                             modified: Date(timeIntervalSince1970: 0), reviewType: .movie, episodeCount: 0, reason: "",
                             guesses: [Guess(name: "黑色骑手 (2008)", destination: "chinese-movies", titleConfidence: 94, destinationConfidence: 62, reason: "weak")])
        return DashboardSnapshot(busy: busy ? "Checking Quark" : nil, lastScan: nil, nextRun: nil, threshold: 70, emby: nil,
                                 quark: .init(dryRun: true, state: nil, detail: nil, log: [], transfers: []),
                                 sources: [], libraries: [.init(id: "chinese-movies", name: "Chinese Movies", kind: "Movies", path: "/m", count: 3, error: nil)],
                                 queue: [item], reports: [Report(type: "Download folder scan", detail: "ok", state: .complete)])
    }
    func startScan() async -> String? { busy ? "Another check is already running." : nil }
    func startQuark() async -> String? { busy ? "Another check is already running." : nil }
    func resolve(id: String, name: String, destination: String) async -> String? {
        resolved.append((id, name, destination)); return id == "abc" ? nil : "Review item not found."
    }
    func dismiss(id: String) async -> String? { nil }
}

@Suite(.serialized) struct WebDashboardTests {
    func request(_ port: UInt16, _ path: String, method: String = "GET", body: Any? = nil) async throws -> (Int, Data) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        r.httpMethod = method
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await URLSession.shared.data(for: r)
        return ((resp as! HTTPURLResponse).statusCode, data)
    }

    @Test func servesPageAndAPI() async throws {
        let backend = FakeBackend()
        let server = WebServer(backend: backend)
        try server.start(port: 0)
        defer { server.stop() }
        let port = server.port
        #expect(port != 0)

        let (pageStatus, page) = try await request(port, "/")
        #expect(pageStatus == 200)
        #expect(String(decoding: page, as: UTF8.self).contains("<title>Auto Organizer</title>"))

        let (stateStatus, stateData) = try await request(port, "/api/state")
        #expect(stateStatus == 200)
        let json = try JSONSerialization.jsonObject(with: stateData) as! [String: Any]
        let queue = json["queue"] as! [[String: Any]]
        #expect(queue.first?["name"] as? String == "黑色骑手 (2008)")
        #expect(((queue.first?["guesses"] as? [[String: Any]])?.first?["destinationConfidence"]) as? Int == 62)

        let (okStatus, _) = try await request(port, "/api/resolve", method: "POST", body: ["id": "abc", "name": "The Dark Knight (2008)", "destination": "foreign-movies"])
        #expect(okStatus == 200)
        #expect(backend.resolved.first?.1 == "The Dark Knight (2008)")

        let (missingStatus, missing) = try await request(port, "/api/resolve", method: "POST", body: ["id": "nope", "name": "x", "destination": "y"])
        #expect(missingStatus == 400)
        #expect(String(decoding: missing, as: UTF8.self).contains("Review item not found"))

        let (badStatus, _) = try await request(port, "/api/resolve", method: "POST", body: ["id": "abc"])
        #expect(badStatus == 400)

        backend.busy = true
        let (busyStatus, _) = try await request(port, "/api/scan", method: "POST", body: [:] as [String: String])
        #expect(busyStatus == 409)

        let (nf, _) = try await request(port, "/nope")
        #expect(nf == 404)
    }

    /// The page must call its API with relative paths, so it also works behind a reverse proxy
    /// under a sub-path (FireFly serves it at /ao/ behind its own login).
    @Test func pageUsesRelativeAPIPaths() {
        #expect(!DashboardPage.html.contains("\"/api/"))
        #expect(DashboardPage.html.contains("api(\"api/state\")"))
    }

    @Test func oldSettingsStillLoad() throws {
        // Settings saved before the web dashboard existed (no "web", fewer Quark fields).
        let old = #"{"sources":[{"id":"quark","name":"Q","path":"/q","skipWhileSyncing":false}],"destinations":[],"embyURL":"http://emby:8096","autoOrganizeThreshold":75,"schedule":{"enabled":false},"quark":{"dryRun":false}}"#
        let c = try JSONDecoder().decode(AppConfig.self, from: Data(old.utf8))
        #expect(c.sources.first?.path == "/q")
        #expect(c.embyURL == "http://emby:8096")
        #expect(c.autoOrganizeThreshold == 75)
        #expect(c.schedule.enabled == false && c.schedule.intervalMinutes == 30)
        #expect(c.quark.dryRun == false && c.quark.shareFolderName == "来自：分享")
        #expect(c.web.enabled && c.web.port == 8080)
    }
}
