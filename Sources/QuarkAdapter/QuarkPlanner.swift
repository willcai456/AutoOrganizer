import Foundation
import OrganizerCore

/// One row read from Quark's `来自：分享` listing.
public struct QuarkRow: Sendable, Hashable, Codable {
    public var name: String
    /// Visible type text, e.g. 文件夹 / 视频, when Quark shows it.
    public var kind: String
    public var hasUpdateBadge: Bool
    /// Quark's 修改时间 text as shown ("今天 12:32", "2026/10/27 16:46"), when readable.
    public var modified: String?

    public init(rawName: String, kind: String, modified: String? = nil) {
        let trimmed = rawName.trimmed
        hasUpdateBadge = PyRegex(#"(?:更新|NEW)\s*$"#, ignoreCase: true).matches(trimmed)
        name = QuarkNames.clean(trimmed)
        self.kind = kind.trimmed
        self.modified = modified?.trimmed.isEmpty == false ? modified!.trimmed : nil
    }

    /// Stable form of `modified`: relative days resolved to a date, so 今天 → 昨天 is not a change.
    /// nil for minute-level relative times ("5分钟前"), which means "changed recently".
    public func normalizedTime(now: Date = Date()) -> String? {
        guard let raw = modified else { return nil }
        let cal = Calendar(identifier: .gregorian)
        func day(_ offset: Int) -> String {
            let d = cal.date(byAdding: .day, value: -offset, to: now)!
            let c = cal.dateComponents([.year, .month, .day], from: d)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        }
        let time = PyRegex(#"(\d{1,2}):(\d{2})"#).search(raw).map { String(format: "%02d:%@", Int($0.group(1)!)!, $0.group(2)!) } ?? ""
        for (word, offset) in [("今天", 0), ("昨天", 1), ("前天", 2)] where raw.hasPrefix(word) { return "\(day(offset)) \(time)".trimmed }
        if let m = PyRegex(#"(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})"#).search(raw) {
            return String(format: "%@-%02d-%02d", m.group(1)!, Int(m.group(2)!)!, Int(m.group(3)!)!) + (time.isEmpty ? "" : " " + time)
        }
        if let m = PyRegex(#"^(\d{1,2})[-/月](\d{1,2})"#).search(raw) {
            return String(format: "%04d-%02d-%02d", cal.component(.year, from: now), Int(m.group(1)!)!, Int(m.group(2)!)!) + (time.isEmpty ? "" : " " + time)
        }
        return nil
    }

    /// Identity of this row as an item *inside* a share folder: files by name, subfolders by name and time
    /// (a season folder that gains episodes gets a newer time).
    public func contentKey(now: Date = Date()) -> String {
        isFolder ? "dir:" + QuarkNames.key(name) + "@" + (normalizedTime(now: now) ?? "?") : QuarkNames.key(name)
    }

    public var isFolder: Bool { ["文件夹", "folder", "目录"].contains(kind.casefolded) || (kind.isEmpty && (name as NSString).pathExtension.isEmpty) }
    public var isVideo: Bool { ["视频", "视频文件", "video"].contains(kind.casefolded) || MediaFS.hasMediaExtension(name) }
    public var isMedia: Bool { isFolder || isVideo }
}

public struct QuarkDecision: Sendable, Hashable, Codable {
    public enum Verdict: String, Sendable, Codable { case download, alreadyLocal, inLibrary, startedBefore, notMedia, needsAttention, ignored, recheck }
    public var row: QuarkRow
    public var verdict: Verdict
    public var why: String
    public init(row: QuarkRow, verdict: Verdict, why: String) { self.row = row; self.verdict = verdict; self.why = why }
}

public extension QuarkDecision.Verdict {
    var label: String {
        switch self {
        case .download: return "Download"
        case .alreadyLocal: return "Already downloaded"
        case .inLibrary: return "Already in library"
        case .startedBefore: return "Downloaded before"
        case .notMedia: return "Not media"
        case .needsAttention: return "Needs your call"
        case .ignored: return "Won't download"
        case .recheck: return "Checking for new files"
        }
    }
}

/// Pure decision logic: which visible share rows to download. No UI access, fully testable.
public struct QuarkPlanner: Sendable {
    public var config: AppConfig
    public init(config: AppConfig) { self.config = config }

    /// Normalized keys of everything at the top level of the download sources (finished or in progress).
    public func localKeys() -> Set<String> {
        var keys = Set<String>()
        for source in config.sources {
            for child in (try? MediaFS.children(source.url)) ?? [] where !child.lastPathComponent.hasPrefix(".") {
                keys.insert(QuarkNames.key(child.lastPathComponent))
            }
        }
        return keys
    }

    public func decide(rows: [QuarkRow], seen: [String: String], emby: EmbyIndex? = nil, lookup: EmbyLookup? = nil,
                       log: ((String) -> Void)? = nil) async -> [QuarkDecision] {
        await decide(rows: rows, memory: seen.mapValues { QuarkMemory(name: "", status: $0) }, emby: emby, lookup: lookup, log: log)
    }

    /// Memory statuses: "started" (downloaded before), "approved" (download anyway), "ignored" (never download).
    ///
    /// A remembered folder is not simply skipped: when Quark shows a different modified time, an update
    /// badge, or nothing was recorded about its contents yet, the verdict is `.recheck` and the caller
    /// opens the folder and passes its rows to `recheck(_:memory:current:)`.
    public func decide(rows: [QuarkRow], memory: [String: QuarkMemory], emby: EmbyIndex? = nil, lookup: EmbyLookup? = nil,
                       now: Date = Date(), log: ((String) -> Void)? = nil) async -> [QuarkDecision] {
        let seen = memory.mapValues(\.status)
        let local = localKeys()
        let movies = MovieGuesser(config: config, library: MovieLibraryIndex.build(config: config), audioLanguages: { _ in [] })
        // Show names are enough here; skipping episode files keeps this to a few seconds on a large library.
        let tv = TVLibraryIndex.build(config: config, includeEpisodes: false)
        var decisions: [QuarkDecision] = []
        var chosen = Set<String>()
        for row in rows {
            let key = QuarkNames.key(row.name)
            func add(_ v: QuarkDecision.Verdict, _ why: String) { decisions.append(QuarkDecision(row: row, verdict: v, why: why)) }
            if !row.isMedia { add(.notMedia, "Not a folder or video."); continue }
            if key.isEmpty { add(.needsAttention, "Name could not be normalized."); continue }
            if local.contains(key) { add(.alreadyLocal, "Already in a download folder (finished or in progress)."); continue }
            if seen[key] == "ignored" { add(.ignored, "Marked “don't download” in the dashboard."); continue }
            if seen[key] == "approved" {
                if !chosen.insert(key).inserted { add(.needsAttention, "Duplicate row in the share listing."); continue }
                add(.download, "Approved in the dashboard (download anyway)."); continue
            }
            if let mem = memory[key], mem.status == "started" {
                guard row.isFolder else { add(.startedBefore, "Downloaded by an earlier check."); continue }
                let time = row.normalizedTime(now: now)
                if mem.contents == nil {
                    add(.recheck, "Downloaded before, but its contents were not recorded yet; reading the folder.")
                } else if row.hasUpdateBadge {
                    add(.recheck, "Downloaded before and Quark shows an update badge; looking for new files.")
                } else if time == nil || time != mem.shareTime {
                    add(.recheck, "Downloaded before; Quark's modified time changed (\(mem.shareTime ?? "?") → \(time ?? row.modified ?? "?")). Looking for new files.")
                } else {
                    add(.startedBefore, "Downloaded before; unchanged since \(time!).")
                }
                continue
            }
            let (year, runs) = MovieGuesser.nameEvidence(row.isFolder ? row.name : EpisodeParser.stem(row.name))
            if !year.isEmpty, !movies.libraryMatches(aliases: runs.map(\.title), year: year).isEmpty {
                add(.inLibrary, "Same title/year already organized in a movie library."); continue
            }
            if case .matched(let show, _) = tv.match(title: row.name) {
                add(row.hasUpdateBadge ? .needsAttention : .inLibrary,
                    row.hasUpdateBadge ? "Series exists in \(show.destination.name) / \(show.name) and the share shows an update badge; check for new episodes manually."
                                       : "Series already in \(show.destination.name) / \(show.name).")
                continue
            }
            if let emby {
                switch await EmbyMatcher.match(rawName: row.isFolder ? row.name : EpisodeParser.stem(row.name), index: emby, lookup: lookup, log: log) {
                case .sure(let item, let why):
                    if item.type == "Series" && row.hasUpdateBadge {
                        add(.needsAttention, "Series already in Emby (\(why)) and the share shows an update badge; check for new episodes, or choose Download anyway.")
                    } else {
                        add(.inLibrary, "Already in Emby: \(why).")
                    }
                    continue
                case .possible(_, let why):
                    add(.needsAttention, "Not downloaded: \(why). Choose Download anyway or Don't download."); continue
                case .none: break
                }
            }
            if !chosen.insert(key).inserted { add(.needsAttention, "Duplicate row in the share listing."); continue }
            add(.download, row.isFolder ? "New containing folder." : "New loose video at the share root.")
        }
        return decisions
    }

    /// Compare a remembered folder's current rows with what was there when it was downloaded.
    /// Returns the decision and the contents to remember.
    public static func recheck(_ row: QuarkRow, memory: QuarkMemory, current: [QuarkRow], now: Date = Date()) -> (QuarkDecision, [String]) {
        let items = current.filter(\.isMedia)
        let keys = items.map { $0.contentKey(now: now) }
        guard let before = memory.contents else {
            return (QuarkDecision(row: row, verdict: .startedBefore,
                                  why: "Downloaded before; recorded its \(items.count) current item(s) so later additions are noticed."), keys)
        }
        let old = Set(before)
        let added = items.filter { !old.contains($0.contentKey(now: now)) }
        guard !added.isEmpty else {
            return (QuarkDecision(row: row, verdict: .startedBefore, why: "Downloaded before; no new files inside (\(items.count) item(s))."), keys)
        }
        let names = added.prefix(3).map(\.name).joined(separator: ", ") + (added.count > 3 ? ", …" : "")
        return (QuarkDecision(row: row, verdict: .download,
                              why: "Downloaded before, but \(added.count) new item(s) appeared inside since: \(names). Downloading the folder again; episodes already in the library are not moved twice."), keys)
    }
}
