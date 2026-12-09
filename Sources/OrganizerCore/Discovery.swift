import Foundation
import CryptoKit

public struct MediaUnit: Sendable, Hashable {
    public var path: URL
    /// Grouped episode files (root-level or season-folder episodes). Empty for single trees/files.
    public var paths: [URL]
    public var name: String
    public var episodeCount: Int
    public var seriesEvidence: String?

    public var members: [URL] { paths.isEmpty ? [path] : paths }
}

public enum Discovery {
    static func key(_ title: String) -> String { EpisodeParser.showKey(title) }

    /// Group root-level episodes by parsed show name; keep downloaded show trees as one unit.
    public static func discoverUnits(root: URL, boundaries: [String]) -> [MediaUnit] {
        guard let children = try? MediaFS.children(root) else { return [] }
        var units: [MediaUnit] = []
        var groups: [String: (name: String, paths: [URL])] = [:]
        var groupOrder: [String] = []
        func addToGroup(_ key: String, _ name: String, _ paths: [URL]) {
            if groups[key] == nil { groups[key] = (name, []); groupOrder.append(key) }
            groups[key]!.paths.append(contentsOf: paths)
        }

        let directFiles = children.filter(MediaFS.isMediaFile)
        var ungrouped: [URL] = []
        var directParsed: [String: [URL]] = [:]
        var directOrder: [String] = []
        for f in directFiles {
            if let p = EpisodeParser.parse(f.path, boundaries: boundaries), !p.title.isEmpty {
                let k = key(p.title)
                if directParsed[k] == nil { directOrder.append(k) }
                directParsed[k, default: []].append(f)
            } else {
                ungrouped.append(f)
            }
        }
        for k in directOrder {
            let files = directParsed[k]!
            groups[k] = (EpisodeParser.parse(files[0].path, boundaries: boundaries)!.title, files)
            groupOrder.append(k)
        }
        for f in ungrouped.sorted(by: { $0.lastPathComponent.casefolded < $1.lastPathComponent.casefolded }) {
            units.append(MediaUnit(path: f, paths: [], name: f.lastPathComponent, episodeCount: 0))
        }

        for child in children where MediaFS.isDirectory(child) && !child.lastPathComponent.hasPrefix(".") {
            let files = MediaFS.mediaFilesBelow(child)
            guard !files.isEmpty else { continue }
            let season = EpisodeParser.seasonFolderNumber(child.lastPathComponent)
            let numeric = EpisodeParser.numberedEpisodeSequence(child)
            if !numeric.isEmpty {
                units.append(MediaUnit(path: child, paths: [], name: child.lastPathComponent, episodeCount: numeric.count,
                                       seriesEvidence: "consecutive numbered episode files"))
                continue
            }
            let inferred = files.map { EpisodeParser.parse($0.path, boundaries: boundaries) }
            if season != nil {
                // A season folder at the source root: group its episodes by parsed show title.
                let identified = zip(files, inferred).compactMap { f, p -> (URL, ParsedEpisode)? in
                    guard let p, !p.title.isEmpty else { return nil }
                    return (f, p)
                }
                if !identified.isEmpty {
                    for (f, p) in identified { addToGroup(key(p.title), p.title, [f]) }
                    continue
                }
            }
            let episodeCount = inferred.compactMap { $0 }.count
            units.append(MediaUnit(path: child, paths: [], name: child.lastPathComponent, episodeCount: episodeCount))
        }

        for k in groupOrder {
            guard let g = groups[k] else { continue }
            let paths = Array(Set(g.paths)).sorted { $0.path.casefolded < $1.path.casefolded }
            guard let first = paths.first else { continue }
            units.append(MediaUnit(path: first.deletingLastPathComponent(), paths: paths, name: g.name, episodeCount: paths.count))
        }
        return units
    }

    /// Stable identity from path, modification time, and size of every member.
    public static func unitID(_ members: [URL]) -> String {
        let signature = members.map { url -> String in
            if let s = MediaFS.stat(url) { return "\(url.path):\(s.mtimeNs):\(s.size)" }
            return url.path
        }.sorted().joined(separator: "\n")
        let digest = SHA256.hash(data: Data(signature.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// True while the unit (or, for grouped episodes, each episode's own folder) is still downloading.
    ///
    /// Fix over legacy: root-level loose episodes are checked individually, so one unrelated
    /// download in the source root no longer hides every finished loose episode.
    public static func isActive(_ unit: MediaUnit, sourceRoot: URL) -> Bool {
        isActive(members: unit.paths.isEmpty ? [unit.path] : unit.paths, grouped: !unit.paths.isEmpty, roots: [sourceRoot])
    }

    /// `roots`: download source roots. A grouped episode's own folder is checked for markers,
    /// but never a whole source root (that would let any unrelated download hold it).
    static func isActive(members: [URL], grouped: Bool, roots: [URL]) -> Bool {
        if !grouped { return members.contains(where: MediaFS.containsDownloadMarker) }
        let rootSet = Set(roots.map { $0.standardizedFileURL.path })
        for p in members {
            if MediaFS.containsDownloadMarker(p) { return true }
            let parent = p.deletingLastPathComponent().standardizedFileURL
            if !rootSet.contains(parent.path), MediaFS.containsDownloadMarker(parent) { return true }
        }
        return false
    }

    /// What the hold check needs to know about the current moment.
    public struct HoldContext: Sendable {
        public var quarkSourceID: String?
        /// Quark has at least one transfer in progress anywhere in its download folder.
        public var quarkBusy: Bool
        public var settle: TimeInterval
        public var now: Date
        public var boundaries: [String]
        public init(quarkSourceID: String?, quarkBusy: Bool, settle: TimeInterval, now: Date = Date(), boundaries: [String]) {
            self.quarkSourceID = quarkSourceID; self.quarkBusy = quarkBusy; self.settle = settle; self.now = now; self.boundaries = boundaries
        }
    }

    /// Why a download must not be guessed or organized yet, or nil when every file is finished.
    ///
    /// TV items are held until the whole show is in: no episode of the same show may still be
    /// downloading (in the same folder or as a loose file beside it), Quark must have no transfer
    /// left (it creates queued episodes only when it starts them), and the files must have settled.
    public static func holdReason(members: [URL], grouped: Bool, isTV: Bool, showName: String,
                                  sourceRoot: URL, sourceID: String, context: HoldContext) -> String? {
        let roots = [sourceRoot] + context.boundaries.map { URL(fileURLWithPath: $0) }
        if isActive(members: members, grouped: grouped, roots: roots) { return "Still downloading." }
        if isTV {
            if grouped, siblingEpisodeDownloading(members: members, showName: showName, boundaries: context.boundaries) {
                return "Other episodes of this show are still downloading."
            }
            // A show folder from a Quark share: Quark creates each episode file only when it starts it,
            // so a folder with no marker can still be waiting for queued episodes.
            if !grouped, context.quarkBusy, sourceID == context.quarkSourceID {
                return "Quark is still downloading. TV shows wait until every Quark transfer finishes, so no episode is left behind."
            }
        }
        if context.settle > 0 {
            let newest = members.compactMap(MediaFS.newestChange).max() ?? .distantPast
            if context.now.timeIntervalSince(newest) < context.settle {
                return "Files changed in the last \(Int((context.settle / 60).rounded(.up))) minute(s); waiting for the download to settle."
            }
        }
        return nil
    }

    /// A download marker next to the grouped episodes whose name parses to the same show.
    static func siblingEpisodeDownloading(members: [URL], showName: String, boundaries: [String]) -> Bool {
        let showKey = key(showName)
        guard !showKey.isEmpty else { return false }
        for dir in Set(members.map { $0.deletingLastPathComponent() }) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where MediaFS.isDownloadMarker(name) {
                var stripped = name
                for m in MediaFS.downloadMarkers where stripped.casefolded.hasSuffix(m) { stripped = String(stripped.dropLast(m.count)) }
                if let p = EpisodeParser.parse(dir.appendingPathComponent(stripped).path, boundaries: boundaries), key(p.title) == showKey { return true }
            }
        }
        return false
    }

    /// Collapse matching episode groups across download sources into one show item.
    /// Returns the merged queue and the number of shows that were consolidated.
    public static func groupQueuedEpisodes(_ queue: [QueueItem], boundaries: [String], makeGuesses: (QueueItem) -> [Guess]) -> ([QueueItem], Int) {
        var buckets: [String: (name: String, items: [QueueItem], paths: [URL])] = [:]
        var order: [String] = []
        var untouched: [QueueItem] = []
        for item in queue {
            let paths = item.sourceURLs
            guard !paths.isEmpty, paths.allSatisfy(MediaFS.exists) else { untouched.append(item); continue }
            let media = paths.flatMap(MediaFS.mediaFilesBelow)
            let titles = media.compactMap { EpisodeParser.parse($0.path, boundaries: boundaries)?.title }.filter { !$0.isEmpty }
            let numericRoots = paths.filter { !EpisodeParser.numberedEpisodeSequence($0).isEmpty }
            let hasStructure = item.episodeCount > 0 || !titles.isEmpty || !numericRoots.isEmpty ||
                paths.contains { $0.pathComponents.contains { EpisodeParser.seasonFolderNumber($0) != nil } }
            let normalized = Set(titles.map(key))
            if !hasStructure || normalized.count > 1 { untouched.append(item); continue }
            let title = titles.first ?? numericRoots.first?.lastPathComponent ?? item.name
            let k = key(title)
            if buckets[k] == nil { buckets[k] = (title, [], []); order.append(k) }
            buckets[k]!.items.append(item)
            buckets[k]!.paths.append(contentsOf: paths)
        }
        var grouped = 0
        for k in order {
            let b = buckets[k]!
            let paths = Array(Set(b.paths)).sorted { $0.path.casefolded < $1.path.casefolded }
            // Season folders of a show still being written stay hidden until the whole show settles.
            if paths.contains(where: MediaFS.containsDownloadMarker) { continue }
            if b.items.count == 1 { untouched.append(contentsOf: b.items); continue }
            let media = Array(Set(paths.flatMap(MediaFS.mediaFilesBelow))).sorted { $0.path.casefolded < $1.path.casefolded }
            guard !media.isEmpty else { untouched.append(contentsOf: b.items); continue }
            let stats = media.compactMap(MediaFS.stat) + paths.compactMap(MediaFS.stat)
            var merged = b.items[0]
            merged.id = unitID(paths)
            merged.name = b.name
            merged.path = paths[0].path
            merged.paths = paths.map(\.path)
            merged.sources = Array(Set(b.items.flatMap(\.sources))).sorted()
            merged.size = media.compactMap(MediaFS.stat).reduce(0) { $0 + $1.size }
            merged.modified = stats.map(\.mtime).max() ?? Date()
            merged.episodeCount = media.count
            merged.reviewType = .tv
            merged.reason = "Grouped \(media.count) episodes across \(paths.count) downloaded location(s) as one show item. Choose the show category once; Emby Season folders are added during organization."
            merged.guesses = makeGuesses(merged)
            untouched.append(merged)
            grouped += 1
        }
        return (untouched, grouped)
    }
}
