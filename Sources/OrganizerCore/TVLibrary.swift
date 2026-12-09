import Foundation

/// Full-library TV index: every show root across all TV destinations with its episode identities.
///
/// This replaces the legacy single-folder prefix match. A downloaded show is compared by
/// normalized title (ignoring a trailing year and punctuation) against *every* show root,
/// so duplicate roots such as `The Bear` and `The Bear (2022)` are found together.
public struct TVLibraryIndex: Sendable {
    public struct Show: Sendable, Hashable {
        public var destination: Destination
        public var url: URL
        public var key: String
        public var year: String
        public var episodes: Set<EpisodeID>
        public var name: String { url.lastPathComponent }
    }

    public var shows: [Show]
    /// TV destinations that could not be read; matching is not trusted while any is unreadable.
    public var unreadable: [Destination]

    static let trailingYear = PyRegex(#"[\s._-]*[(（\[]?((?:19|20)\d{2})[)）\]]?\s*$"#)

    /// Normalized series identity: casefolded words without punctuation, trailing year removed.
    public static func seriesKey(_ title: String) -> (key: String, year: String) {
        var t = EpisodeParser.cleanShowTitle(title)
        t = PyRegex(#"\s+(?:更新|合集|全集|全季)$"#).sub("", in: t)
        var year = ""
        if let m = trailingYear.search(t), m.range.location > 0 {
            year = m.group(1) ?? ""
            t = m.prefix
        }
        return (EpisodeParser.showKey(t), year)
    }

    /// Parsed identity per library file path. A file's path fully determines its identity,
    /// so repeat scans only parse files that are new since the last scan.
    private static let idCacheLock = NSLock()
    nonisolated(unsafe) private static var idCache: [String: EpisodeID?] = [:]

    public static func episodeIdentities(in show: URL) -> Set<EpisodeID> {
        var ids = Set<EpisodeID>()
        for media in MediaFS.mediaFilesBelow(show) {
            let key = show.path + "\u{0}" + media.path
            idCacheLock.lock(); let cached = idCache[key]; idCacheLock.unlock()
            let id: EpisodeID?
            if let cached { id = cached } else {
                id = identity(of: media, in: show)
                idCacheLock.lock(); idCache[key] = .some(id); idCacheLock.unlock()
            }
            if let id { ids.insert(id) }
        }
        return ids
    }

    static func identity(of media: URL, in show: URL) -> EpisodeID? {
        if let p = EpisodeParser.parse(media, boundaries: [show]) { return p.id }
        let parents = EpisodeParser.parentNames(media.path, boundaries: [show.path])
        if let season = parents.lazy.compactMap(EpisodeParser.seasonFolderNumber).first,
           let n = EpisodeParser.looseEpisodeNumber.match(EpisodeParser.stem(media.path).trimmed)?.group(1), let e = Int(n) {
            return EpisodeID(season: season, episode: e)
        }
        return nil
    }

    public static func build(config: AppConfig, includeEpisodes: Bool = true) -> TVLibraryIndex {
        var shows: [Show] = []
        var unreadable: [Destination] = []
        for dest in config.uniqueFolders(config.tvDestinations) {
            guard (try? MediaFS.listing(dest.url)) != nil else { unreadable.append(dest); continue }
            for folder in MediaFS.childDirectories(dest.url).map({ dest.url.appendingPathComponent($0) }) {
                let (key, year) = seriesKey(folder.lastPathComponent)
                guard !key.isEmpty else { continue }
                shows.append(Show(destination: dest, url: folder, key: key, year: year, episodes: includeEpisodes ? episodeIdentities(in: folder) : []))
            }
        }
        return TVLibraryIndex(shows: shows, unreadable: unreadable)
    }

    public enum MatchResult: Sendable {
        case none
        /// One canonical root plus every duplicate root of the same series (all in one destination).
        case matched(canonical: Show, all: [Show])
        /// Same series found under more than one category; needs a person to decide.
        case ambiguous([Show])
    }

    public func match(title: String) -> MatchResult {
        let (key, year) = Self.seriesKey(title)
        guard !key.isEmpty else { return .none }
        let found = shows.filter { $0.key == key && (year.isEmpty || $0.year.isEmpty || $0.year == year) }
        guard !found.isEmpty else { return .none }
        if Set(found.map(\.destination.id)).count > 1 { return .ambiguous(found) }
        // Canonical root: the one holding the most episodes; then a year-qualified name; then the shortest name.
        let canonical = found.sorted {
            if $0.episodes.count != $1.episodes.count { return $0.episodes.count > $1.episodes.count }
            if $0.year.isEmpty != $1.year.isEmpty { return !$0.year.isEmpty }
            return $0.name.count < $1.name.count
        }[0]
        return .matched(canonical: canonical, all: found)
    }
}

/// TV naming guesses: legacy `review_suggestions`, corroborated by the full-library index.
public struct TVGuesser: Sendable {
    public var config: AppConfig
    public var library: TVLibraryIndex
    public init(config: AppConfig, library: TVLibraryIndex) { self.config = config; self.library = library }

    static let childTerms = ["kids", "children", "儿童", "少儿", "幼儿", "亲子"]

    /// Category tag Media Scout writes after the year in a show folder it saves to Quark, from TMDb:
    /// "Bluey (2018) 儿童", "繁花 (2023) 华语", "Black Mirror (2011) 外语". Not part of the show's name.
    static let folderTag = PyRegex(#"\(\d{4}\)\s+(儿童|华语|外语)$"#)

    /// The destination a folder tag asks for, if any.
    public static func taggedDestination(_ name: String) -> String? {
        switch folderTag.search(name.trimmed)?.group(1) {
        case "儿童": return "kids-tv"
        case "华语": return "chinese-tv"
        case "外语": return "foreign-tv"
        default: return nil
        }
    }

    /// Legacy offline guesses (no library knowledge).
    public func baseSuggestions(for item: QueueItem) -> [Guess] {
        let boundaries = config.sources.map(\.path)
        let media = item.sourceURLs.flatMap(MediaFS.mediaFilesBelow)
        let parsed = media.compactMap { EpisodeParser.parse($0.path, boundaries: boundaries)?.title }.filter { !$0.isEmpty }
        var title = (!parsed.isEmpty && Set(parsed.map(\.casefolded)).count == 1) ? parsed[0] : item.name
        let tagged = Self.taggedDestination(item.name)
        if let m = Self.folderTag.search(title.trimmed), let tag = m.group(1) {
            title = String(title.trimmed.dropLast(tag.count)).trimmed
        }
        title = PyRegex(#"\s+(?:更新|合集|全集|全季)$"#, ignoreCase: true).sub("", in: title).trimmed
        title = PyRegex(#"\s+\(\d{4}\)$"#).sub("", in: title).trimmed
        guard !title.isEmpty else { return [] }
        let compact = PyRegex(#"[\s=，,：:]+"#).sub("", in: title)
        let hasHan = title.containsHan
        let isKids = Self.childTerms.contains { title.casefolded.contains($0) }
        let destination = tagged ?? (isKids ? "kids-tv" : (hasHan ? "chinese-tv" : "foreign-tv"))
        // A tag comes from TMDb (genre and original language), so it is strong evidence.
        let destConfidence = tagged != nil ? 90 : (isKids ? 82 : (hasHan ? 70 : 62))
        let titleConfidence = parsed.isEmpty ? 52 : 78
        var guesses = [Guess(name: title, destination: destination, titleConfidence: titleConfidence, destinationConfidence: destConfidence,
                             reason: parsed.isEmpty ? "Taken from the containing show folder; the numeric episode filenames contain no title metadata."
                                                    : "Episode filenames agree on this title.")]
        if !compact.isEmpty, compact != title {
            guesses.append(Guess(name: compact, destination: destination, titleConfidence: max(25, titleConfidence - 15),
                                 destinationConfidence: destConfidence, reason: "Same folder-name evidence with punctuation spacing normalized."))
        }
        return Array(guesses.prefix(2))
    }

    public func suggestions(for item: QueueItem) -> [Guess] {
        let base = baseSuggestions(for: item)
        guard let first = base.first else { return base }
        switch library.match(title: first.name) {
        case .none:
            return base
        case .ambiguous(let shows):
            let places = shows.map { "\($0.destination.name) / \($0.name)" }.joined(separator: ", ")
            var g = first
            g.destinationConfidence = min(g.destinationConfidence, 50)
            g.reason = "This series already exists under more than one category (\(places)); choose the right one."
            return [g] + base.dropFirst()
        case .matched(let canonical, let all):
            let titleScore = first.titleConfidence >= 78 ? 95 : 80
            let dupNote = all.count > 1 ? " Duplicate roots found: \(all.map(\.name).joined(separator: ", ")); new episodes go to the one with the most episodes." : ""
            let g = Guess(name: canonical.name, destination: canonical.destination.id, titleConfidence: titleScore, destinationConfidence: 96,
                          reason: "Matches the existing show \(canonical.destination.name) / \(canonical.name) by normalized title.\(dupNote) Only missing episodes are added.",
                          aliases: all.map(\.name), existingShowPath: canonical.url.path)
            return [g] + base
        }
    }
}
