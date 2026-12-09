import Foundation

public struct SourceStatus: Sendable, Hashable, Identifiable {
    public enum State: String, Sendable { case scanned = "Scanned", syncing = "Syncing — skipped", unavailable = "Unavailable" }
    public var id: String { source.id }
    public var source: SourceFolder
    public var state: State
    public var discovered: Int
    public var error: String?
}

public struct ScanSummary: Sendable {
    public var discovered = 0
    public var grouped = 0
    public var autoMovies = 0
    /// Downloads left alone because some of their files are not finished yet.
    public var held: [String] = []
    public var autoEpisodes = 0
    public var sources: [SourceStatus] = []
}

/// The local organizer: scan → reconcile → discover → group → guess → auto-organize clean cases.
/// It never touches Quark; the Quark adapter runs separately and calls `scan()` first.
public final class Organizer: @unchecked Sendable {
    public let store: Store
    public private(set) var config: AppConfig
    private let lock = NSRecursiveLock()
    /// Injectable for tests (ffprobe-free) and offline runs.
    public var audioLanguages: (@Sendable ([URL]) -> Set<String>)?

    public init(store: Store, config: AppConfig) {
        self.store = store
        self.config = config
    }

    public func updateConfig(_ c: AppConfig) throws {
        let problems = c.problems
        guard problems.isEmpty else { throw ConfigError(problems: problems) }
        lock.lock(); defer { lock.unlock() }
        config = c
        try store.saveConfig(c)
    }

    var boundaries: [String] { config.sources.map(\.path) }

    func holdContext() -> Discovery.HoldContext {
        let quarkID = config.quark.downloadSourceID
        let quarkBusy = config.source(id: quarkID).map { MediaFS.containsDownloadMarker($0.url) } ?? false
        return Discovery.HoldContext(quarkSourceID: quarkID, quarkBusy: quarkBusy,
                                     settle: TimeInterval(max(0, config.downloadSettleMinutes) * 60), boundaries: boundaries)
    }

    /// Hold check for an item already in the review queue.
    func holdReason(_ item: QueueItem, context: Discovery.HoldContext) -> String? {
        let urls = item.sourceURLs
        guard let first = urls.first, let source = config.sources.first(where: { MediaFS.isInside(first, $0.url) }) else { return nil }
        return Discovery.holdReason(members: urls, grouped: !item.paths.isEmpty, isTV: item.reviewType == .tv || item.episodeCount > 0,
                                    showName: item.name, sourceRoot: source.url, sourceID: source.id, context: context)
    }

    func report(_ type: String, _ detail: String, _ state: ReportState = .complete) {
        try? store.addReport(Report(type: type, detail: detail, state: state))
    }

    /// Both library indexes, built once per scan and shared by every lookup.
    struct Libraries {
        var tv: TVLibraryIndex
        var movies: MovieLibraryIndex
        init(config: AppConfig) { tv = TVLibraryIndex.build(config: config); movies = MovieLibraryIndex.build(config: config) }
    }

    /// ffprobe results by file identity, so unchanged files are never probed twice.
    private var audioCache: [String: Set<String>] = [:]

    func cachedAudioLanguages(_ media: [URL]) -> Set<String> {
        if let custom = audioLanguages { return custom(media) }
        guard let first = media.first else { return [] }
        let key = first.path + ":" + (MediaFS.stat(first).map { "\($0.size):\($0.mtimeNs)" } ?? "")
        if let hit = audioCache[key] { return hit }
        let result = FFProbe.audioLanguages(media, ffprobePath: config.ffprobePath)
        audioCache[key] = result
        return result
    }

    func categoryGuesses(for item: QueueItem, libraries: Libraries) -> [Guess] {
        switch item.reviewType {
        case .tv: return TVGuesser(config: config, library: libraries.tv).suggestions(for: item)
        case .movie:
            return MovieGuesser(config: config, library: libraries.movies, audioLanguages: { self.cachedAudioLanguages($0) }).suggestions(for: item)
        }
    }

    /// Guesses mapped onto the configured layout. In the simple layout the category does not matter, so a
    /// guess is never held back for an unsure category.
    func guesses(for item: QueueItem, libraries: Libraries) -> [Guess] {
        let kind: MediaKind = item.reviewType == .tv ? .tvShows : .movies
        return categoryGuesses(for: item, libraries: libraries).map { g in
            var g = g
            g.destination = config.libraryID(forGuess: g.destination, kind: kind)
            if config.layout == .simple { g.destinationConfidence = 100 }
            return g
        }
    }

    /// Report moves that were interrupted mid-way (crash/power loss) so a person can inspect them.
    public func reportInterruptedMoves() {
        for (plan, done) in store.interruptedPlans() {
            let pending = plan.steps.dropFirst(done).prefix(3).map { "\($0.source) → \($0.target)" }.joined(separator: "; ")
            report("Interrupted move needs inspection",
                   "\(plan.title): \(done) of \(plan.steps.count) file(s) had moved when the app stopped. Remaining: \(pending)",
                   .needsAttention)
            try? store.acknowledgeInterrupted(plan.id)
        }
    }

    // MARK: Scan

    @discardableResult
    public func scan(recordEmpty: Bool = true, progress: ((String) -> Void)? = nil) -> ScanSummary {
        lock.lock(); defer { lock.unlock() }
        var summary = ScanSummary()
        // Never scan or move anything until every folder has been chosen in Settings.
        guard !config.needsSetup else { return summary }
        // Phase timings go into the scan report, so a slow scan shows exactly where the time went.
        var timings: [(String, TimeInterval)] = []
        var phaseStart = Date()
        func phase(_ next: String) {
            if let last = timings.last, last.1 < 0 { timings[timings.count - 1].1 = Date().timeIntervalSince(phaseStart) }
            phaseStart = Date()
            timings.append((next, -1))
            progress?(next)
        }
        phase("Reading download folders")
        var scannable: [String: URL] = [:]
        for source in config.sources {
            let root = source.url
            do {
                _ = try MediaFS.children(root)
            } catch {
                summary.sources.append(SourceStatus(source: source, state: .unavailable, discovered: 0, error: error.localizedDescription))
                continue
            }
            if source.skipWhileSyncing && MediaFS.containsDownloadMarker(root) {
                summary.sources.append(SourceStatus(source: source, state: .syncing, discovered: 0))
                continue
            }
            scannable[source.id] = root
            summary.sources.append(SourceStatus(source: source, state: .scanned, discovered: 0))
        }

        var queue = reconcile(store.queue(), scanned: Set(scannable.keys))
        phase("Indexing Emby libraries")
        let libraries = Libraries(config: config)
        phase("Finding new downloads")
        var known = Set(queue.map(\.id))
        let processed = store.processedIDs()
        let hold = holdContext()

        for source in config.sources {
            guard let root = scannable[source.id] else { continue }
            var count = 0
            for unit in Discovery.discoverUnits(root: root, boundaries: boundaries) {
                let isTV = unit.episodeCount > 0 || unit.seriesEvidence != nil
                if Discovery.holdReason(members: unit.members, grouped: !unit.paths.isEmpty, isTV: isTV, showName: unit.name,
                                        sourceRoot: root, sourceID: source.id, context: hold) != nil {
                    summary.held.append(unit.name); continue
                }
                let id = Discovery.unitID(unit.members)
                if known.contains(id) || processed.contains(id) { continue }
                // The same download seen earlier with fewer files (e.g. more episodes arrived since):
                // replace the old review item instead of listing the download twice.
                let memberPaths = Set(unit.members.flatMap { m in [m.path] + MediaFS.mediaFilesBelow(m).map(\.path) })
                queue.removeAll { old in
                    let oldPaths = old.sourcePaths
                    return oldPaths.contains { memberPaths.contains($0) } || unit.members.contains { m in oldPaths.contains { MediaFS.isInside(URL(fileURLWithPath: $0), m) } }
                }
                let stats = unit.members.compactMap(MediaFS.stat)
                let mediaStats = unit.members.flatMap(MediaFS.mediaFilesBelow).compactMap(MediaFS.stat)
                let reason = unit.episodeCount > 1 ? "Grouped \(unit.episodeCount) episodes as one show item. Confirm the show category once; season folders are added during organization."
                    : unit.episodeCount == 1 ? "One episode was detected; organization will place it in the correct season folder."
                    : "Confirm the category and organized name before moving."
                var item = QueueItem(id: id, name: unit.name, path: unit.path.path, paths: unit.paths.map(\.path), sources: [source.id],
                                     size: mediaStats.reduce(0) { $0 + $1.size },
                                     modified: (stats + mediaStats).map(\.mtime).max() ?? Date(),
                                     reviewType: (unit.episodeCount > 0 || unit.seriesEvidence != nil) ? .tv : .movie,
                                     episodeCount: unit.episodeCount, seriesEvidence: unit.seriesEvidence,
                                     reason: reason, guesses: [])
                queue.append(item)
                known.insert(id)
                count += 1
            }
            summary.discovered += count
            if let i = summary.sources.firstIndex(where: { $0.source.id == source.id }) { summary.sources[i].discovered = count }
        }

        phase("Grouping episodes")
        let (grouped, groupedCount) = Discovery.groupQueuedEpisodes(queue, boundaries: boundaries) { _ in [] }
        queue = grouped
        summary.grouped = groupedCount
        if groupedCount > 0 { report("TV episodes grouped", "Grouped episode files from \(groupedCount) show(s) into one review item per show.") }

        // Every queued item gets a fresh recommendation before it is shown or auto-organized.
        phase("Making suggestions (\(queue.count) item(s))")
        var heldIDs = Set<String>()
        for i in queue.indices {
            if queue[i].episodeCount > 0 { queue[i].reviewType = .tv }
            queue[i].guesses = guesses(for: queue[i], libraries: libraries)
            // Re-evaluated every scan: an earlier block (collision, still downloading) may no longer apply.
            queue[i].blockedReason = nil
            if let why = holdReason(queue[i], context: hold) {
                queue[i].blockedReason = "Waiting: \(why)"
                heldIDs.insert(queue[i].id)
            }
        }

        phase("Organizing clean matches")
        let (waiting, ready) = (queue.filter { heldIDs.contains($0.id) }, queue.filter { !heldIDs.contains($0.id) })
        queue = waiting + autoOrganize(ready, libraries: libraries, summary: &summary)
        phase("done")
        timings.removeLast()
        let total = timings.reduce(0) { $0 + $1.1 }
        let timingNote = String(format: " Took %.1fs", total) + (total >= 5
            ? " (" + timings.filter { $0.1 >= 0.5 }.map { String(format: "%@ %.1fs", $0.0.lowercased(), $0.1) }.joined(separator: ", ") + ")."
            : ".")
        try? store.replaceQueue(queue)
        try? store.setMeta("last_scan", String(Date().timeIntervalSince1970))

        let auto = summary.autoMovies + summary.autoEpisodes
        if summary.discovered > 0 || groupedCount > 0 || auto > 0 || recordEmpty {
            let perSource = summary.sources.map { s in
                s.state == .scanned ? "\(s.source.name): \(s.discovered)" : "\(s.source.name): \(s.state.rawValue.lowercased())\(s.error.map { " (\($0))" } ?? "")"
            }.joined(separator: "; ")
            let autoNote = auto > 0 ? "; \(summary.autoEpisodes) episode(s) and \(summary.autoMovies) movie(s) auto-organized" : ""
            let anyUnavailable = summary.sources.contains { $0.state == .unavailable }
            let heldNote = summary.held.isEmpty ? "" : " Waiting for \(summary.held.count) unfinished download(s): \(summary.held.prefix(5).joined(separator: ", "))\(summary.held.count > 5 ? ", …" : "")."
            report("Download folder scan", "\(perSource); \(summary.discovered) new item(s) total\(autoNote).\(heldNote)\(timingNote)", anyUnavailable ? .needsAttention : .complete)
        }
        return summary
    }

    /// Drop resolved entries; keep entries whose source was not scanned (unavailable ≠ empty).
    func reconcile(_ queue: [QueueItem], scanned: Set<String>) -> [QueueItem] {
        func owner(_ path: URL) -> String? { config.sources.first { MediaFS.isInside(path, $0.url) }?.id }
        var out: [QueueItem] = []
        for var item in queue {
            let paths = item.sourceURLs
            var retained: [URL] = []
            for p in paths {
                let o = owner(p) ?? item.sources.first
                guard let o, scanned.contains(o) else { retained.append(p); continue }
                let t = MediaFS.inspectTree(p)
                if !t.readable || t.hasMarkers || !t.media.isEmpty { retained.append(p) }
            }
            if retained.isEmpty { continue }
            if !item.paths.isEmpty && retained.count != paths.count {
                let media = Array(Set(retained.flatMap { MediaFS.inspectTree($0).media }))
                item.paths = retained.map(\.path)
                item.path = retained[0].path
                if !media.isEmpty {
                    item.size = media.compactMap(MediaFS.stat).reduce(0) { $0 + $1.size }
                    if item.episodeCount > 0 { item.episodeCount = media.count }
                    item.modified = media.compactMap(MediaFS.stat).map(\.mtime).max() ?? item.modified
                }
                item.id = Discovery.unitID(retained)
            }
            out.append(item)
        }
        return out
    }

    // MARK: Automatic organization (both scores strictly above the threshold, no confirmation)

    func autoOrganize(_ queue: [QueueItem], libraries: Libraries, summary: inout ScanSummary) -> [QueueItem] {
        let library = libraries.tv
        var retained: [QueueItem] = []
        let threshold = config.autoOrganizeThreshold
        for var item in queue {
            guard let guess = item.guesses.first, guess.passes(threshold: threshold),
                  let dest = config.destination(id: guess.destination),
                  item.sourceURLs.allSatisfy(MediaFS.exists),
                  !item.sourceURLs.contains(where: MediaFS.containsDownloadMarker) else {
                retained.append(item); continue
            }
            do {
                switch (item.reviewType, dest.kind) {
                case (.movie, .movies):
                    let aliases = guess.aliases.isEmpty ? [guess.name] : guess.aliases
                    let year = MovieGuesser.year.search(guess.name)?.group(1) ?? ""
                    let matches = MovieGuesser(config: config, library: libraries.movies, audioLanguages: { _ in [] }).libraryMatches(aliases: aliases, year: year)
                    if MediaFS.exists(dest.url.appendingPathComponent(guess.name)) || !matches.isEmpty {
                        item.blockedReason = "A same-title movie folder already exists (\(matches.map { "\($0.destination.name) / \($0.folderName)" }.joined(separator: ", "))); review for a duplicate or alternate cut before moving."
                        retained.append(item); continue
                    }
                    let plan = try MovePlanner.moviePlan(source: item.sourceURLs[0], destinationRoot: dest.url, name: guess.name)
                    try MovePlanner.execute(plan, journal: store)
                    try? store.markProcessed(item.id)
                    report("Movie organized", "\(item.name) → \(dest.name) / \(guess.name) (\(guess.titleConfidence)% title, \(guess.destinationConfidence)% category; no matching movie folder found)")
                    summary.autoMovies += 1
                case (.tv, .tvShows):
                    if !library.unreadable.isEmpty {
                        item.blockedReason = "TV library folder unreadable (\(library.unreadable.map(\.name).joined(separator: ", "))); cannot check for duplicates."
                        retained.append(item); continue
                    }
                    let (plan, existing, merging) = try tvPlan(for: item, guess: guess, destination: dest, library: library)
                    if plan.episodeCount == 0 {
                        item.blockedReason = "All \(plan.skippedDuplicateEpisodes.count) episode(s) already exist in \(dest.name) / \(guess.name). Held for review — these may be alternate versions."
                        retained.append(item); continue
                    }
                    try MovePlanner.execute(plan, journal: store)
                    try? store.markProcessed(item.id)
                    let leftover = plan.leftInPlace.isEmpty ? "" : " \(plan.leftInPlace.count) file(s) left in the download folder: \(plan.leftInPlace.prefix(3).joined(separator: "; "))."
                    report(merging ? "TV episodes added to existing show" : "TV show organized",
                           "\(item.name) → \(dest.name) / \(guess.name) (\(plan.episodeCount) episode(s) added; \(existing.count) already present; \(guess.titleConfidence)% title, \(guess.destinationConfidence)% category).\(leftover)")
                    summary.autoEpisodes += plan.episodeCount
                default:
                    retained.append(item)
                }
            } catch {
                item.blockedReason = "Automatic organization stopped: \(error.localizedDescription)"
                retained.append(item)
            }
        }
        return retained
    }

    func tvPlan(for item: QueueItem, guess: Guess, destination: Destination, library: TVLibraryIndex) throws -> (MovePlan, Set<EpisodeID>, Bool) {
        let showFolder: URL
        if let existingPath = guess.existingShowPath { showFolder = URL(fileURLWithPath: existingPath) }
        else { showFolder = destination.url.appendingPathComponent(try MovePlanner.validateName(guess.name)) }
        var existing = Set<EpisodeID>()
        if case .matched(_, let all) = library.match(title: showFolder.lastPathComponent) {
            for show in all where show.destination.id == destination.id { existing.formUnion(show.episodes) }
        }
        if MediaFS.isDirectory(showFolder) { existing.formUnion(TVLibraryIndex.episodeIdentities(in: showFolder)) }
        let merging = MediaFS.isDirectory(showFolder)
        let plan = try MovePlanner.tvPlan(sources: item.sourceURLs, showFolder: showFolder, existingEpisodes: existing,
                                          boundaries: boundaries, merging: merging)
        return (plan, existing, merging)
    }

    // MARK: Manual actions

    public enum ResolveError: LocalizedError {
        case notFound, badDestination, message(String)
        public var errorDescription: String? {
            switch self {
            case .notFound: return "Review item not found."
            case .badDestination: return "Choose one of the configured library categories."
            case .message(let m): return m
            }
        }
    }

    /// Apply a person's title/destination choice with the same collision rules.
    @discardableResult
    public func resolve(itemID: String, name rawName: String, destinationID: String) throws -> String {
        lock.lock(); defer { lock.unlock() }
        var queue = store.queue()
        guard let item = queue.first(where: { $0.id == itemID }) else { throw ResolveError.notFound }
        guard let dest = config.destination(id: destinationID) else { throw ResolveError.badDestination }
        let name = try MovePlanner.validateName(rawName)
        guard item.sourceURLs.allSatisfy(MediaFS.exists), MediaFS.isDirectory(dest.url) else {
            throw ResolveError.message("The source item or destination folder is no longer available; nothing was moved.")
        }
        if let why = holdReason(item, context: holdContext()) {
            throw ResolveError.message("\(why) Nothing was moved; try again when the download has finished.")
        }
        let detail: String
        switch dest.kind {
        case .movies:
            if !item.paths.isEmpty { throw ResolveError.message("These files were grouped as episodes of one TV show. Choose a TV Shows destination; nothing was moved.") }
            let plan = try MovePlanner.moviePlan(source: item.sourceURLs[0], destinationRoot: dest.url, name: name)
            try MovePlanner.execute(plan, journal: store)
            detail = "\(item.name) → \(dest.name) / \(name)"
            report("Movie organized", detail)
        case .tvShows:
            let library = TVLibraryIndex.build(config: config)
            var guess = Guess(name: name, destination: dest.id, titleConfidence: 100, destinationConfidence: 100, reason: "Chosen manually.")
            if MediaFS.isDirectory(dest.url.appendingPathComponent(name)) { guess.existingShowPath = dest.url.appendingPathComponent(name).path }
            let (plan, existing, merging) = try tvPlan(for: item, guess: guess, destination: dest, library: library)
            if plan.episodeCount == 0 {
                throw ResolveError.message("All \(plan.skippedDuplicateEpisodes.count) episode(s) already exist in \(dest.name) / \(name); nothing was moved. Dismiss this item if the download is a duplicate.")
            }
            try MovePlanner.execute(plan, journal: store)
            let leftover = plan.leftInPlace.isEmpty ? "" : " \(plan.leftInPlace.count) file(s) left in place (already present)."
            detail = "\(item.name) → \(dest.name) / \(name) (\(plan.episodeCount) episode(s) placed in Season folders\(merging ? ", merged into existing show; \(existing.count) already present" : "")).\(leftover)"
            report(merging ? "TV episodes added to existing show" : "TV show organized", detail)
        }
        try? store.markProcessed(item.id)
        queue.removeAll { $0.id == item.id }
        try store.replaceQueue(queue)
        scan(recordEmpty: false)
        return detail
    }

    /// Hide an item permanently (e.g. a confirmed duplicate). Its files are left untouched.
    public func dismiss(itemID: String) throws {
        lock.lock(); defer { lock.unlock() }
        var queue = store.queue()
        guard let item = queue.first(where: { $0.id == itemID }) else { throw ResolveError.notFound }
        try store.markProcessed(item.id)
        queue.removeAll { $0.id == itemID }
        try store.replaceQueue(queue)
        report("Review item dismissed", "\(item.name) was dismissed; its files were left in \(item.path).")
    }

    public var lastScan: Date? {
        store.meta("last_scan").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
    }
}
