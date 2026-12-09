import Foundation

/// One movie or series in the Emby library, with every name Emby knows it by.
public struct EmbyItem: Codable, Sendable, Hashable {
    public var name: String
    public var originalTitle: String
    public var sortName: String
    public var year: Int?
    /// "Movie" or "Series".
    public var type: String
    /// e.g. ["Tmdb": "269149", "Imdb": "tt2948356"].
    public var providerIds: [String: String]

    public init(name: String, originalTitle: String = "", sortName: String = "", year: Int?, type: String, providerIds: [String: String] = [:]) {
        self.name = name; self.originalTitle = originalTitle; self.sortName = sortName
        self.year = year; self.type = type; self.providerIds = providerIds
    }

    public var label: String { year.map { "\(name) (\($0))" } ?? name }
}

/// A title found by Emby's own metadata search (the same search as Emby's "Identify"; it uses
/// Emby's TMDb/TVDb providers, so no separate TMDb key is needed).
public struct EmbyRemoteResult: Sendable, Hashable {
    public var name: String
    public var year: Int?
    public var providerIds: [String: String]
    public init(name: String, year: Int?, providerIds: [String: String]) { self.name = name; self.year = year; self.providerIds = providerIds }
}

public protocol EmbyLookup: Sendable {
    func libraryItems() async throws -> [EmbyItem]
    /// `type`: "Movie" or "Series".
    func remoteSearch(type: String, name: String, year: Int?) async throws -> [EmbyRemoteResult]
}

public enum EmbyError: LocalizedError {
    case notConfigured, http(Int, String), badResponse
    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "No Emby API key in Settings."
        case .http(let code, let path): return "Emby returned HTTP \(code) for \(path)."
        case .badResponse: return "Emby sent a response the app could not read."
        }
    }
}

/// Emby REST client (API key from Emby → Settings → Advanced → API Keys).
public struct EmbyClient: EmbyLookup {
    public var baseURL: String
    public var apiKey: String
    public var timeout: TimeInterval = 20

    public init(baseURL: String, apiKey: String) { self.baseURL = baseURL; self.apiKey = apiKey }

    func url(_ path: String, _ query: [URLQueryItem] = []) throws -> URL {
        guard !apiKey.isEmpty else { throw EmbyError.notConfigured }
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if !base.lowercased().hasSuffix("/emby") { base += "/emby" }
        guard var c = URLComponents(string: base + path) else { throw EmbyError.badResponse }
        c.queryItems = query.isEmpty ? nil : query
        guard let u = c.url else { throw EmbyError.badResponse }
        return u
    }

    func send(_ request: URLRequest, path: String) async throws -> Data {
        var r = request
        r.timeoutInterval = timeout
        r.setValue(apiKey, forHTTPHeaderField: "X-Emby-Token")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw EmbyError.http(code, path) }
        return data
    }

    struct ItemsResponse: Decodable { var Items: [RawItem] }
    struct RawItem: Decodable {
        var Name: String?; var OriginalTitle: String?; var SortName: String?
        var ProductionYear: Int?; var `Type`: String?; var ProviderIds: [String: String]?
    }

    public func libraryItems() async throws -> [EmbyItem] {
        let u = try url("/Items", [
            .init(name: "Recursive", value: "true"),
            .init(name: "IncludeItemTypes", value: "Movie,Series"),
            .init(name: "Fields", value: "OriginalTitle,ProductionYear,ProviderIds,SortName"),
            .init(name: "EnableImages", value: "false"),
        ])
        let data = try await send(URLRequest(url: u), path: "/Items")
        guard let decoded = try? JSONDecoder().decode(ItemsResponse.self, from: data) else { throw EmbyError.badResponse }
        return decoded.Items.compactMap { i in
            guard let name = i.Name, !name.isEmpty else { return nil }
            return EmbyItem(name: name, originalTitle: i.OriginalTitle ?? "", sortName: i.SortName ?? "", year: i.ProductionYear,
                            type: i.Type ?? "", providerIds: i.ProviderIds ?? [:])
        }
    }

    struct RawRemote: Decodable { var Name: String?; var ProductionYear: Int?; var ProviderIds: [String: String]? }

    public func remoteSearch(type: String, name: String, year: Int?) async throws -> [EmbyRemoteResult] {
        let path = "/Items/RemoteSearch/\(type)"
        var req = URLRequest(url: try url(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var info: [String: Any] = ["Name": name]
        if let year { info["Year"] = year }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["SearchInfo": info, "IncludeDisabledProviders": true])
        let data = try await send(req, path: path)
        guard let decoded = try? JSONDecoder().decode([RawRemote].self, from: data) else { throw EmbyError.badResponse }
        return decoded.compactMap { r in
            guard let n = r.Name else { return nil }
            return EmbyRemoteResult(name: n, year: r.ProductionYear, providerIds: r.ProviderIds ?? [:])
        }
    }
}

/// Every name and provider ID in the Emby library, for matching download names that differ from
/// the organized folder name (other language, alternate title, corrected spelling).
public struct EmbyIndex: Sendable {
    public var items: [EmbyItem]
    var byKey: [String: [Int]] = [:]
    var byProvider: [String: [Int]] = [:]

    static func providerKey(_ k: String, _ v: String) -> String { k.lowercased() + ":" + v.trimmed.lowercased() }

    public init(items: [EmbyItem]) {
        self.items = items
        for (i, item) in items.enumerated() {
            for n in Set([item.name, item.originalTitle, item.sortName].map(MovieGuesser.aliasKey)) where !n.isEmpty {
                byKey[n, default: []].append(i)
            }
            for (k, v) in item.providerIds where !v.trimmed.isEmpty {
                byProvider[Self.providerKey(k, v), default: []].append(i)
            }
        }
    }

    public func named(_ title: String) -> [EmbyItem] {
        (byKey[MovieGuesser.aliasKey(title)] ?? []).map { items[$0] }
    }

    public func withProviderIDs(_ ids: [String: String]) -> [EmbyItem] {
        var seen = Set<Int>()
        return ids.flatMap { byProvider[Self.providerKey($0.key, $0.value)] ?? [] }.filter { seen.insert($0).inserted }.map { items[$0] }
    }

    /// Items whose Chinese name contains `fragment` (at least two Han characters).
    public func hanContaining(_ fragment: String) -> [EmbyItem] {
        guard fragment.count >= 2 else { return [] }
        return items.filter { [$0.name, $0.originalTitle].contains { $0.containsHan && $0.contains(fragment) } }
    }
}

/// Does a Quark share name refer to something already in Emby?
public enum EmbyMatcher {
    public enum Result: Sendable {
        case none
        /// Confident: an exact name/original-title match, or the full title resolves to the same TMDb/IMDb/TVDb ID.
        case sure(EmbyItem, String)
        /// Plausible but not certain (partial title, no year): a person decides.
        case possible([EmbyItem], String)
    }

    static let hanRun = PyRegex(#"[\x{3400}-\x{9fff}]{2,}"#)

    static func yearOK(_ item: EmbyItem, _ year: Int?) -> Bool {
        guard let year, let y = item.year else { return true }
        return abs(y - year) <= 1
    }

    static func labels(_ items: [EmbyItem]) -> String { items.prefix(3).map(\.label).joined(separator: ", ") }

    /// Search phrases: the full title first, then each script run, then bare Chinese fragments.
    public static func queries(for rawName: String) -> (year: Int?, full: String, parts: [String], han: [String]) {
        var name = QuarkNames.clean(rawName)
        name = PyRegex(#"\s+(?:更新|合集|全集|全季)$"#).sub("", in: name)
        let (y, runs) = MovieGuesser.nameEvidence(name)
        let full = runs.map(\.title).joined(separator: " ").collapsedWhitespace
        // Single short Latin words ("Crazy", "city") are too generic to search on their own.
        let parts = runs.map(\.title).filter { $0 != full && ($0.containsHan ? $0.count >= 2 : $0.split(separator: " ").count >= 2) }
        let han = hanRun.findAll(full).filter { $0 != full && !parts.contains($0) }
        return (Int(y), full, Array(NSOrderedSet(array: parts)) as! [String], Array(NSOrderedSet(array: han)) as! [String])
    }

    public static func match(rawName: String, index: EmbyIndex, lookup: EmbyLookup?, log: ((String) -> Void)? = nil) async -> Result {
        let (year, full, parts, han) = queries(for: rawName)
        guard !full.isEmpty else { return .none }

        // 1. Exact name / original title / sort name.
        let exactFull = index.named(full).filter { yearOK($0, year) }
        if let hit = exactFull.first {
            if year != nil || hit.type == "Series" { return .sure(hit, "same title as Emby's \(hit.label)") }
            return .possible(exactFull, "same title as Emby's \(labels(exactFull)) but the share name has no year")
        }
        let exactParts = parts.flatMap { index.named($0) }.filter { yearOK($0, year) }
        if let hit = exactParts.first, year != nil, Set(exactParts).count == 1 {
            return .sure(hit, "“\(parts.first { !index.named($0).isEmpty } ?? full)” is Emby's \(hit.label)")
        }

        // 2. Emby's metadata search → provider IDs → library.
        var possible = Set(exactParts)
        var reasons: [String] = []
        if let lookup {
            for (q, isFull) in [(full, true)] + (parts + han).prefix(2).map({ ($0, false) }) {
                for type in ["Movie", "Series"] {
                    let results: [EmbyRemoteResult]
                    do { results = try await lookup.remoteSearch(type: type, name: q, year: isFull ? year : nil) }
                    catch { log?("Emby search for “\(q)” failed: \(error.localizedDescription)"); continue }
                    // Only the top few results; a full-title search's first result is the strong one.
                    for (rank, r) in results.prefix(isFull ? 3 : 5).enumerated() {
                        let inLibrary = index.withProviderIDs(r.providerIds).filter { yearOK($0, year) }
                        guard let hit = inLibrary.first else { continue }
                        if isFull, rank == 0, year == nil || r.year.map({ abs($0 - year!) <= 1 }) ?? false {
                            return .sure(hit, "“\(full)” is \(r.name)\(r.year.map { " (\($0))" } ?? "") on TMDb, already in Emby as \(hit.label)")
                        }
                        possible.formUnion(inLibrary)
                        reasons.append("“\(q)” → \(r.name)")
                    }
                }
            }
        }

        // 3. A Chinese fragment of the name inside a Chinese title in Emby (疯狂动物城 ⊃ 动物).
        for f in ([full] + parts + han) where f.containsHan {
            for frag in hanRun.findAll(f) {
                let hits = index.hanContaining(frag).filter { yearOK($0, year) }
                if !hits.isEmpty, hits.count <= 3 { possible.formUnion(hits); reasons.append("“\(frag)” appears in \(labels(hits))") }
            }
        }
        if !possible.isEmpty {
            let list = Array(possible).sorted { $0.name < $1.name }
            return .possible(list, "may already be in Emby as \(labels(list)) (\(reasons.prefix(2).joined(separator: "; ")))")
        }
        return .none
    }
}
