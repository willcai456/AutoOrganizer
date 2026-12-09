import Foundation
import Testing
@testable import OrganizerCore
@testable import QuarkAdapter

/// Emby's metadata search, faked: title → results (keyed "Movie|金爆行动").
struct FakeLookup: EmbyLookup {
    var results: [String: [EmbyRemoteResult]] = [:]
    func libraryItems() async throws -> [EmbyItem] { [] }
    func remoteSearch(type: String, name: String, year: Int?) async throws -> [EmbyRemoteResult] { results["\(type)|\(name)"] ?? [] }
}

@Suite struct EmbyMatchTests {
    // Emby with Chinese metadata for one film and English for another, as a real mixed library looks.
    let index = EmbyIndex(items: [
        EmbyItem(name: "疯狂动物城", originalTitle: "Zootopia", sortName: "疯狂动物城", year: 2016, type: "Movie", providerIds: ["Tmdb": "269149"]),
        EmbyItem(name: "Operation Fortune: Ruse de guerre", originalTitle: "Operation Fortune: Ruse de guerre", year: 2023, type: "Movie",
                 providerIds: ["Tmdb": "726759", "Imdb": "tt7985704"]),
        EmbyItem(name: "急诊室的奇迹", originalTitle: "Miracle in the ER", year: 2024, type: "Series", providerIds: ["Tvdb": "999"]),
        EmbyItem(name: "动物世界", year: 2018, type: "Movie", providerIds: ["Tmdb": "1"]),
    ])
    let lookup = FakeLookup(results: [
        "Movie|金爆行动": [EmbyRemoteResult(name: "Operation Fortune: Ruse de guerre", year: 2023, providerIds: ["Tmdb": "726759"])],
    ])

    func verdict(_ name: String, kind: String = "文件夹", seen: [String: String] = [:]) async throws -> QuarkDecision {
        let tree = try Fixture.Tree(sources: [:], library: [:])
        let d = await QuarkPlanner(config: tree.config).decide(rows: [QuarkRow(rawName: name, kind: kind)], seen: seen, emby: index, lookup: lookup)
        return d[0]
    }

    @Test func originalTitleMatchSkipsDownload() async throws {
        let d = try await verdict("Zootopia.2016.1080p.BluRay")
        #expect(d.verdict == .inLibrary, "\(d.why)")
    }

    @Test func translatedTitleResolvesThroughEmbySearch() async throws {
        let d = try await verdict("金爆行动 (2023) 4K HDR & DV")
        #expect(d.verdict == .inLibrary, "\(d.why)")
        #expect(d.why.contains("Operation Fortune"))
    }

    @Test func mixedLanguageNameIsHeldForAPerson() async throws {
        // "Crazy 动物city" = 疯狂动物城: 动物 appears in Emby's Chinese title, so it is not downloaded blindly.
        let d = try await verdict("Crazy 动物city")
        #expect(d.verdict == .needsAttention, "\(d.why)")
        #expect(d.why.contains("疯狂动物城"))
    }

    @Test func existingSeriesWithDifferentDecorationIsInLibrary() async throws {
        let d = try await verdict("急诊室的奇迹 更新")
        #expect(d.verdict == .needsAttention, "update badge on an existing series is surfaced: \(d.why)")
        let plain = try await verdict("急诊室的奇迹")
        #expect(plain.verdict == .inLibrary, "\(plain.why)")
    }

    @Test func unknownTitleDownloads() async throws {
        #expect(try await verdict("Brand New Film 2025").verdict == .download)
    }

    @Test func personChoicesOverrideMatching() async throws {
        let approved = try await verdict("Crazy 动物city", seen: [QuarkNames.key("Crazy 动物city"): "approved"])
        #expect(approved.verdict == .download)
        let ignored = try await verdict("Brand New Film 2025", seen: [QuarkNames.key("Brand New Film 2025"): "ignored"])
        #expect(ignored.verdict == .ignored)
    }

    @Test func clientParsesEmbyResponses() async throws {
        StubProtocol.handler = { req in
            #expect(req.value(forHTTPHeaderField: "X-Emby-Token") == "k")
            if req.url!.path == "/emby/Items" {
                #expect(req.url!.query!.contains("IncludeItemTypes=Movie,Series"))
                return #"{"Items":[{"Name":"疯狂动物城","OriginalTitle":"Zootopia","ProductionYear":2016,"Type":"Movie","ProviderIds":{"Tmdb":"269149"}}],"TotalRecordCount":1}"#
            }
            #expect(req.url!.path == "/emby/Items/RemoteSearch/Movie" && req.httpMethod == "POST")
            return #"[{"Name":"Zootopia","ProductionYear":2016,"ProviderIds":{"Tmdb":"269149"}}]"#
        }
        URLProtocol.registerClass(StubProtocol.self)
        defer { URLProtocol.unregisterClass(StubProtocol.self) }
        let client = EmbyClient(baseURL: "http://emby.test:8096/", apiKey: "k")
        let items = try await client.libraryItems()
        #expect(items == [EmbyItem(name: "疯狂动物城", originalTitle: "Zootopia", year: 2016, type: "Movie", providerIds: ["Tmdb": "269149"])])
        let found = try await client.remoteSearch(type: "Movie", name: "疯狂动物城", year: nil)
        #expect(found.first?.providerIds["Tmdb"] == "269149")
        await #expect(throws: EmbyError.self) { try await EmbyClient(baseURL: "http://emby.test", apiKey: "").libraryItems() }
    }
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> String)?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "emby.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.handler?(request) ?? ""
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
