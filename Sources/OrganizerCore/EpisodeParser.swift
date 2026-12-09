import Foundation

public struct EpisodeID: Hashable, Codable, Sendable, Comparable {
    public var season: Int
    public var episode: Int
    public init(season: Int, episode: Int) { self.season = season; self.episode = episode }
    public static func < (a: EpisodeID, b: EpisodeID) -> Bool { (a.season, a.episode) < (b.season, b.episode) }
    public var code: String { String(format: "S%02dE%02d", season, episode) }
}

public struct ParsedEpisode: Hashable, Sendable {
    public var title: String
    public var season: Int
    public var episode: Int
    public var id: EpisodeID { EpisodeID(season: season, episode: episode) }
}

/// Episode/season parsing ported from the legacy `parse_episode_name` family.
///
/// Intentional fixes over the legacy rules (see README "Behavior changes"):
/// - `SxxEyy` followed by `_` or letters (e.g. `S05E16_Felina`) is recognized.
/// - Filenames that are only an episode marker (`S01E05.mkv`, `第01集.mp4`) take the title from the folder.
/// - When a filename has no season, the nearest season folder (`Season 2`, `第2季`) supplies it.
/// - Leading release-group tags like `[Group]` are removed from show titles.
public enum EpisodeParser {
    static let patterns: [PyRegex] = [
        PyRegex(#"^(?:(?<title>.*?)[ ._\-]+)?S(?<season>\d{1,2})[ ._\-]*E(?<episode>\d{1,3})(?:v\d|(?!\d))"#, ignoreCase: true),
        PyRegex(#"^(?<title>.*?)[ ._\-]+(?<season>\d{1,2})x(?<episode>\d{1,3})(?:\b|v\d)"#, ignoreCase: true),
        PyRegex(#"^(?<title>.*?)[ ._\-]*第(?<season>\d{1,2})季[ ._\-]*第(?<episode>\d{1,3})集"#),
        PyRegex(#"^(?<title>.*?)[ ._\-]*第(?<episode>\d{1,3})集"#),
        PyRegex(#"^(?<title>.*?)[ ._\-]+(?<episode>\d{1,3})集"#),
        PyRegex(#"^(?<title>.+?)[ ._\-]+(?:E|EP|Episode)\s*(?<episode>\d{1,3})(?:\b|v\d)"#, ignoreCase: true),
    ]
    static let seasonFolder = PyRegex(#"^(?:season|series|s)\s*0*(\d{1,2})$|^第\s*(\d{1,2})\s*季$"#, ignoreCase: true)
    static let genericRoots: Set<String> = [".", "downloads", "quark", "同步空间", "来自：分享"]

    public static func stem(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
    }

    public static func cleanShowTitle(_ value: String) -> String {
        var v = PyRegex(#"[._]+"#).sub(" ", in: value)
        v = PyRegex(#"\[[^\]]*(?:1080p|2160p|720p|web[- .]?dl|bluray|x26[45]|h\.?26[45])[^\]]*\]"#, ignoreCase: true).sub(" ", in: v)
        v = PyRegex(#"\b(?:2160p|1080p|720p|480p|4k|uhd|web[- .]?dl|webrip|bluray|bdrip|h\.?264|h\.?265|x26[45]|hevc|avc|aac|dts|proper|repack)\b.*$"#, ignoreCase: true).sub(" ", in: v)
        v = PyRegex(#"[\s\-_.]+$"#).sub("", in: v).trimmed
        v = PyRegex(#"\s+"#).sub(" ", in: v)
        // Fix: drop leading release-group tags, keeping the title if anything remains.
        let withoutGroup = PyRegex(#"^(?:\s*\[[^\]]*\]\s*)+"#).sub("", in: v).trimmed
        if !withoutGroup.isEmpty { v = withoutGroup }
        return v
    }

    public static func seasonFolderNumber(_ name: String) -> Int? {
        let n = name.trimmed
        if ["special", "specials", "ova"].contains(n.casefolded) { return 0 }
        guard let m = seasonFolder.match(n), m.range.length == (n as NSString).length else { return nil }
        return Int(m.group(1) ?? m.group(2) ?? "")
    }

    /// Parent folder names from nearest to farthest, stopping before any boundary (a source root).
    static func parentNames(_ path: String, boundaries: [String]) -> [String] {
        var comps = (path as NSString).pathComponents
        comps.removeLast()
        let boundarySet = Set(boundaries.map { ($0 as NSString).standardizingPath })
        var names: [String] = []
        while !comps.isEmpty {
            let current = NSString.path(withComponents: comps)
            if boundarySet.contains((current as NSString).standardizingPath) { break }
            names.append(comps.removeLast())
        }
        return names.filter { $0 != "/" }
    }

    /// (series title, season, episode) when a filename carries an episode marker.
    public static func parse(_ path: String, boundaries: [String] = []) -> ParsedEpisode? {
        let s = stem(path)
        for pattern in patterns {
            guard let m = pattern.search(s) else { continue }
            guard let episode = Int(m.group("episode") ?? "") else { continue }
            let parents = parentNames(path, boundaries: boundaries)
            var season = Int(m.group("season") ?? "")
            if season == nil {
                season = parents.lazy.compactMap(seasonFolderNumber).first
            }
            var title = cleanShowTitle(m.group("title") ?? "")
            if title.isEmpty {
                for parent in parents where !parent.isEmpty && seasonFolderNumber(parent) == nil && !genericRoots.contains(parent.casefolded) {
                    title = cleanShowTitle(parent)
                    break
                }
            }
            return ParsedEpisode(title: title, season: season ?? 1, episode: episode)
        }
        return nil
    }

    public static func parse(_ url: URL, boundaries: [URL] = []) -> ParsedEpisode? {
        parse(url.path, boundaries: boundaries.map(\.path))
    }

    static let looseEpisodeNumber = PyRegex(#"^(?:episode|ep|e|第)?\s*0*(\d{1,3})(?:集)?(?:\b|[._ -]|$)"#, ignoreCase: true)

    /// Episode number including season-folder files named `01.mkv`.
    public static func episodeNumber(_ path: String, boundaries: [String] = []) -> Int? {
        if let p = parse(path, boundaries: boundaries) { return p.episode }
        guard let m = looseEpisodeNumber.match(stem(path).trimmed) else { return nil }
        return Int(m.group(1) ?? "")
    }

    public static func season(_ path: String, boundaries: [String] = []) -> Int {
        if let p = parse(path, boundaries: boundaries) { return p.season }
        for name in parentNames(path, boundaries: boundaries) {
            if let s = seasonFolderNumber(name) { return s }
        }
        return 1
    }

    /// A folder whose media files are all direct children named with consecutive numbers (≥3).
    public static func numberedEpisodeSequence(_ url: URL) -> [URL] {
        guard MediaFS.isDirectory(url) else { return [] }
        let files = MediaFS.mediaFilesBelow(url)
        guard files.count >= 3 else { return [] }
        var numbers: [Int] = []
        for f in files {
            let st = stem(f.path)
            guard f.deletingLastPathComponent().standardizedFileURL == url.standardizedFileURL,
                  !st.isEmpty, st.allSatisfy(\.isNumber), let n = Int(st) else { return [] }
            numbers.append(n)
        }
        numbers.sort()
        guard Set(numbers).count == numbers.count, numbers == Array(numbers[0]...numbers[numbers.count - 1]) else { return [] }
        return files
    }

    /// Normalized show key used for grouping and library comparison.
    public static func showKey(_ title: String) -> String {
        PyRegex(#"[^\w]+"#).sub(" ", in: title.casefolded).trimmed
    }
}
