import Foundation

public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case movies = "Movies"
    case tvShows = "TV Shows"
}

public struct Destination: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var kind: MediaKind
    public var group: String
    public var path: String

    public init(id: String, name: String, kind: MediaKind, group: String, path: String) {
        self.id = id; self.name = name; self.kind = kind; self.group = group; self.path = path
    }
    public var url: URL { URL(fileURLWithPath: path) }
}

public struct SourceFolder: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var path: String
    /// Skip this source while any download marker is present anywhere below it (Baidu sync behavior).
    public var skipWhileSyncing: Bool

    public init(id: String, name: String, path: String, skipWhileSyncing: Bool = false) {
        self.id = id; self.name = name; self.path = path; self.skipWhileSyncing = skipWhileSyncing
    }
    public var url: URL { URL(fileURLWithPath: path) }
}

/// How the Emby libraries are split.
public enum LibraryLayout: String, Codable, Sendable, CaseIterable {
    /// Six libraries: Chinese / Foreign / Kids × Movies / TV Shows. Downloads are sorted by category.
    case categories
    /// Two libraries: one Movies, one TV Shows. Only movie-or-TV matters; there is no category step.
    case simple
}

public struct ScheduleConfig: Codable, Sendable, Hashable {
    public var enabled: Bool = true
    public var timeZone: String = TimeZone.current.identifier
    /// Default: around the clock, every 30 minutes (00:00 … 23:30).
    public var firstMinuteOfDay: Int = 0
    public var lastMinuteOfDay: Int = 23 * 60 + 30
    public var intervalMinutes: Int = 30
    /// Run the Quark share check in each scheduled slot (after the local scan).
    public var includeQuark: Bool = true
    public init() {}
}

public struct QuarkConfig: Codable, Sendable, Hashable {
    public var appPath: String = "/Applications/QuarkCloudDrive.app"
    public var shareFolderName: String = "来自：分享"
    /// Source id whose folder Quark downloads into.
    public var downloadSourceID: String = "quark"
    /// On-screen labels the adapter looks for. Editable because Quark's UI text can change between versions.
    public var homeLabels: [String] = ["首页", "主页", "我的文件", "全部文件"]
    /// The tab that returns Home to its root file list from inside any folder (首页 alone does not).
    public var rootLabels: [String] = ["全部"]
    public var refreshLabels: [String] = ["刷新"]
    public var downloadLabels: [String] = ["下载"]
    public var confirmLabels: [String] = ["确定", "开始下载", "下载"]
    public var transferLabels: [String] = ["传输", "传输列表", "下载中"]
    public var emptyStateLabels: [String] = ["暂无文件", "没有文件", "文件夹为空", "空文件夹", "到空白处上传文件"]
    /// Close Quark pop-ups (share-updated notices, promotions, tips) before each step.
    public var dismissPopups: Bool = true
    /// Buttons that close a pop-up. Only these (or a small icon in the pop-up's top-right corner) are pressed.
    public var popupCloseLabels: [String] = ["关闭", "取消", "我知道了", "知道了", "以后再说", "下次再说", "稍后", "暂不", "跳过",
                                             "不了", "残忍拒绝", "忽略", "×", "✕", "╳", "Close", "Cancel", "Not now", "Later"]
    /// "Don't show again" checkboxes ticked before closing, so the same pop-up stays away.
    public var popupDontShowLabels: [String] = ["不再提示", "不再显示", "不再弹出", "今日不再", "以后不再"]
    /// Read and decide only; never press Download. Use for the first runs on a new Quark version.
    public var dryRun: Bool = true
    /// Save a window screenshot at each step (needs Screen Recording permission).
    public var saveAuditScreenshots: Bool = true
    public init() {}
}

public struct AppConfig: Codable, Sendable, Hashable {
    public var sources: [SourceFolder]
    public var destinations: [Destination]
    public var layout: LibraryLayout = .categories
    public var embyURL: String = "http://127.0.0.1:8096"
    /// Emby → Settings → Advanced → API Keys. Lets the Quark check compare share names with every
    /// title Emby knows (original titles, other languages, TMDb/IMDb IDs). Empty = folder names only.
    public var embyAPIKey: String = ""
    public var ffprobePath: String? = nil
    public var autoOrganizeThreshold: Int = 70
    /// A download is left alone until nothing in it has changed for this many minutes.
    public var downloadSettleMinutes: Int = 3
    public var schedule = ScheduleConfig()
    public var quark = QuarkConfig()
    public var web = WebConfig()

    public init(sources: [SourceFolder], destinations: [Destination]) {
        self.sources = sources
        self.destinations = destinations
    }

    public func destination(id: String) -> Destination? { destinations.first { $0.id == id } }
    public func source(id: String) -> SourceFolder? { sources.first { $0.id == id } }
    public var movieDestinations: [Destination] { destinations.filter { $0.kind == .movies } }
    public var tvDestinations: [Destination] { destinations.filter { $0.kind == .tvShows } }

    /// Group+kind lookup, e.g. ("Chinese", .tvShows) → chinese-tv.
    public func destination(group: String, kind: MediaKind) -> Destination? {
        destinations.first { $0.group == group && $0.kind == kind }
    }

    /// First-run settings: no folders are preset. The user picks the Quark download folder, any other
    /// download sources and the six library folders in Settings before anything is scanned or moved.
    public static var starter: AppConfig {
        AppConfig(
            sources: [
                SourceFolder(id: "quark", name: "Quark downloads", path: ""),
            ],
            destinations: [
                Destination(id: "chinese-movies", name: "Chinese Movies", kind: .movies, group: "Chinese", path: ""),
                Destination(id: "chinese-tv", name: "Chinese TV Shows", kind: .tvShows, group: "Chinese", path: ""),
                Destination(id: "foreign-movies", name: "Foreign Movies", kind: .movies, group: "Foreign", path: ""),
                Destination(id: "foreign-tv", name: "Foreign TV Shows", kind: .tvShows, group: "Foreign", path: ""),
                Destination(id: "kids-movies", name: "Kids Movies", kind: .movies, group: "Kids", path: ""),
                Destination(id: "kids-tv", name: "Kids TV Shows", kind: .tvShows, group: "Kids", path: ""),
            ]
        )
    }

    /// The library slots for a layout, all without folders.
    public static func libraries(for layout: LibraryLayout) -> [Destination] {
        switch layout {
        case .categories: return starter.destinations
        case .simple: return [
            Destination(id: "movies", name: "Movies", kind: .movies, group: "All", path: ""),
            Destination(id: "tv", name: "TV Shows", kind: .tvShows, group: "All", path: ""),
        ]
        }
    }

    /// Switches the library layout, carrying folders over where it can: simple → categories puts the Movies
    /// folder in every movie slot and the TV folder in every TV slot; categories → simple keeps the first
    /// folder chosen for each kind.
    public mutating func setLayout(_ new: LibraryLayout) {
        guard new != layout else { return }
        let old = destinations
        func firstPath(_ kind: MediaKind) -> String { old.first { $0.kind == kind && !$0.path.isEmpty }?.path ?? "" }
        destinations = Self.libraries(for: new).map { var d = $0; d.path = firstPath(d.kind); return d }
        layout = new
    }

    /// Maps a guesser's library id onto this layout. The guessers always think in categories
    /// ("kids-tv", "foreign-movies"…); in the simple layout those become the one library of that kind.
    public func libraryID(forGuess id: String, kind: MediaKind) -> String {
        if destination(id: id) != nil { return id }
        return destinations.first { $0.kind == kind }?.id ?? id
    }

    /// Library slots with each folder listed once. Several slots may share a folder (one big TV library used
    /// for Chinese, Foreign and Kids); indexing it once keeps a show from looking like it is in two categories.
    public func uniqueFolders(_ list: [Destination]) -> [Destination] {
        var seen = Set<String>()
        return list.filter { d in
            let key = URL(fileURLWithPath: (d.path as NSString).expandingTildeInPath).standardizedFileURL.path
            return seen.insert(key).inserted
        }
    }

    /// True until every source and library has a folder. Scans and Quark checks do nothing until then.
    public var needsSetup: Bool { !problems.isEmpty }
}

// MARK: Source folders

public struct ConfigError: LocalizedError, Equatable {
    public let problems: [String]
    public var errorDescription: String? { "Settings not saved:\n• " + problems.joined(separator: "\n• ") }
}

extension AppConfig {
    /// Adds a download source with a new unique id (e.g. FireFly's hand-off inbox) and returns it.
    @discardableResult
    public mutating func addSource(name: String = "New source", path: String = "") -> SourceFolder {
        var n = sources.count + 1
        while sources.contains(where: { $0.id == "source-\(n)" }) { n += 1 }
        let source = SourceFolder(id: "source-\(n)", name: name, path: path)
        sources.append(source)
        return source
    }

    /// The Quark download source can't be removed (the Quark check writes into it).
    public func canRemoveSource(id: String) -> Bool { id != quark.downloadSourceID && sources.count > 1 }

    /// Problems that would make scans unsafe or ambiguous. Empty = fine to save.
    /// A folder inside another source would be scanned twice; a source and a library inside each other
    /// would rescan what was just organized.
    public var problems: [String] {
        var out: [String] = []
        func norm(_ p: String) -> String {
            let t = p.trimmingCharacters(in: .whitespaces)
            return (t as NSString).expandingTildeInPath.trimmingTrailingSlashes
        }
        func inside(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") }

        func set(_ p: String) -> Bool { norm(p).hasPrefix("/") }

        for s in sources {
            if s.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("A download source has no name.") }
            if !set(s.path) { out.append("“\(s.name)” needs a full folder path (starting with /).") }
        }
        for d in destinations where !set(d.path) {
            out.append("Choose a folder for the \(d.name) library.")
        }
        if Set(sources.map(\.id)).count != sources.count { out.append("Two download sources share an id.") }
        for m in uniqueFolders(movieDestinations) where set(m.path) {
            for t in uniqueFolders(tvDestinations) where set(t.path) && (inside(norm(m.path), norm(t.path)) || inside(norm(t.path), norm(m.path))) {
                out.append("The \(m.name) and \(t.name) libraries are the same folder or inside each other. Movies and TV shows need separate folders.")
            }
        }
        for (i, a) in sources.enumerated() where set(a.path) {
            for b in sources[(i + 1)...] where set(b.path) && (inside(norm(a.path), norm(b.path)) || inside(norm(b.path), norm(a.path))) {
                out.append("“\(a.name)” and “\(b.name)” are the same folder or inside each other.")
            }
            for d in destinations where set(d.path) && (inside(norm(a.path), norm(d.path)) || inside(norm(d.path), norm(a.path))) {
                out.append("“\(a.name)” and the \(d.name) library are the same folder or inside each other.")
            }
        }
        if source(id: quark.downloadSourceID) == nil { out.append("Choose which source Quark downloads land in (Settings → Quark).") }
        return out
    }
}

private extension String {
    var trimmingTrailingSlashes: String {
        var s = self
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

/// Family web dashboard: no login, meant for the home network and Tailscale only.
public struct WebConfig: Codable, Sendable, Hashable {
    public var enabled: Bool = true
    public var port: Int = 8080
    public init() {}
}

// MARK: Tolerant decoding
// Settings saved by an older version may lack newer fields. Missing fields take their defaults
// instead of failing the whole decode (which would silently reset every setting).

extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T { ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
}

extension WebConfig {
    enum CodingKeys: String, CodingKey { case enabled, port }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = WebConfig()
        enabled = c.value(.enabled, d.enabled); port = c.value(.port, d.port)
    }
}

extension ScheduleConfig {
    enum CodingKeys: String, CodingKey { case enabled, timeZone, firstMinuteOfDay, lastMinuteOfDay, intervalMinutes, includeQuark }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = ScheduleConfig()
        enabled = c.value(.enabled, d.enabled); timeZone = c.value(.timeZone, d.timeZone)
        firstMinuteOfDay = c.value(.firstMinuteOfDay, d.firstMinuteOfDay); lastMinuteOfDay = c.value(.lastMinuteOfDay, d.lastMinuteOfDay)
        intervalMinutes = c.value(.intervalMinutes, d.intervalMinutes); includeQuark = c.value(.includeQuark, d.includeQuark)
    }
}

extension QuarkConfig {
    enum CodingKeys: String, CodingKey {
        case appPath, shareFolderName, downloadSourceID, homeLabels, rootLabels, refreshLabels, downloadLabels, confirmLabels
        case transferLabels, emptyStateLabels, dryRun, saveAuditScreenshots, dismissPopups, popupCloseLabels, popupDontShowLabels
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = QuarkConfig()
        appPath = c.value(.appPath, d.appPath); shareFolderName = c.value(.shareFolderName, d.shareFolderName)
        downloadSourceID = c.value(.downloadSourceID, d.downloadSourceID); homeLabels = c.value(.homeLabels, d.homeLabels)
        rootLabels = c.value(.rootLabels, d.rootLabels)
        refreshLabels = c.value(.refreshLabels, d.refreshLabels); downloadLabels = c.value(.downloadLabels, d.downloadLabels)
        confirmLabels = c.value(.confirmLabels, d.confirmLabels); transferLabels = c.value(.transferLabels, d.transferLabels)
        emptyStateLabels = c.value(.emptyStateLabels, d.emptyStateLabels); dryRun = c.value(.dryRun, d.dryRun)
        saveAuditScreenshots = c.value(.saveAuditScreenshots, d.saveAuditScreenshots)
        dismissPopups = c.value(.dismissPopups, d.dismissPopups)
        popupCloseLabels = c.value(.popupCloseLabels, d.popupCloseLabels)
        popupDontShowLabels = c.value(.popupDontShowLabels, d.popupDontShowLabels)
    }
}

extension AppConfig {
    enum CodingKeys: String, CodingKey { case sources, destinations, layout, embyURL, embyAPIKey, ffprobePath, autoOrganizeThreshold, downloadSettleMinutes, schedule, quark, web }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig.starter
        self.init(sources: c.value(.sources, d.sources), destinations: c.value(.destinations, d.destinations))
        layout = c.value(.layout, LibraryLayout.categories)
        embyURL = c.value(.embyURL, d.embyURL)
        embyAPIKey = c.value(.embyAPIKey, d.embyAPIKey)
        ffprobePath = (try? c.decodeIfPresent(String.self, forKey: .ffprobePath)) ?? nil
        autoOrganizeThreshold = c.value(.autoOrganizeThreshold, d.autoOrganizeThreshold)
        downloadSettleMinutes = c.value(.downloadSettleMinutes, d.downloadSettleMinutes)
        schedule = c.value(.schedule, d.schedule); quark = c.value(.quark, d.quark); web = c.value(.web, d.web)
    }
}
