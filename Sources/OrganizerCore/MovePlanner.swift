import Foundation

public struct MoveStep: Codable, Sendable, Hashable {
    public var source: String
    public var target: String
    public init(source: URL, target: URL) { self.source = source.path; self.target = target.path }
    public var sourceURL: URL { URL(fileURLWithPath: source) }
    public var targetURL: URL { URL(fileURLWithPath: target) }
}

/// A complete, validated-before-execution set of file moves. Nothing moves until every step validates.
public struct MovePlan: Codable, Sendable, Hashable {
    public var id: UUID = UUID()
    public var title: String
    public var steps: [MoveStep]
    /// Source directories removed afterwards only if they ended up truly empty.
    public var cleanupDirectories: [String]
    /// Files intentionally left in place (duplicate episodes, colliding extras), with why.
    public var leftInPlace: [String] = []
    public var episodeCount: Int = 0
    public var skippedDuplicateEpisodes: [EpisodeID] = []
}

public enum PlanError: LocalizedError, Equatable {
    case nothingToMove(String)
    case collision(String)
    case sourceMissing(String)
    case unidentifiedEpisode(String)
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .nothingToMove(let s), .invalidName(let s): return s
        case .collision(let name): return "A same-name file or folder already exists (\(name)); nothing was moved."
        case .sourceMissing(let p): return "The source is no longer available (\(p)); nothing was moved."
        case .unidentifiedEpisode(let n): return "Could not identify the episode number in \(n); nothing was moved."
        }
    }
}

public protocol MoveJournal: Sendable {
    func begin(_ plan: MovePlan) throws
    func stepCompleted(planID: UUID, index: Int) throws
    func finish(planID: UUID, succeeded: Bool, note: String) throws
}

public enum MovePlanner {
    static let extrasFolders: Set<String> = ["extras", "specials", "shorts", "scenes", "featurettes", "behind the scenes", "deleted scenes", "interviews", "trailers"]
    static let ignoredNames: Set<String> = [".DS_Store"]

    public static func validateName(_ raw: String) throws -> String {
        let name = raw.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !name.isEmpty else { throw PlanError.invalidName("Enter a folder name for this media.") }
        guard name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0"), !name.contains(":") else {
            throw PlanError.invalidName("The organized name cannot contain path separators.")
        }
        return name
    }

    static func isSidecar(_ file: URL, of video: URL) -> String? {
        let fs = EpisodeParser.stem(file.path), vs = EpisodeParser.stem(video.path)
        guard file != video, fs == vs || fs.hasPrefix(vs + ".") || fs.hasPrefix(vs + "-") else { return nil }
        return String(fs.dropFirst(vs.count))
    }

    static func ext(_ url: URL) -> String {
        let e = url.pathExtension
        return e.isEmpty ? "" : "." + e
    }

    /// Every regular non-hidden file below `root`, with the directories visited.
    static func treeFiles(_ root: URL) -> (files: [URL], dirs: [URL]) {
        var files: [URL] = [], dirs: [URL] = []
        for entry in MediaFS.walk(root) {
            dirs.append(entry.directory)
            for name in entry.files where !name.hasPrefix(".") && !ignoredNames.contains(name) {
                let f = entry.directory.appendingPathComponent(name)
                if MediaFS.isFile(f) { files.append(f) }
            }
        }
        return (files.sorted { $0.path.casefolded < $1.path.casefolded }, dirs)
    }

    // MARK: Movies

    /// Movie plan: `Name (Year)/Name (Year).ext`, cuts labelled, sidecars renamed with their video, extras untouched.
    /// The target folder must not exist: cuts are never merged into an existing movie folder.
    public static func moviePlan(source: URL, destinationRoot: URL, name rawName: String) throws -> MovePlan {
        let name = try validateName(rawName)
        guard MediaFS.exists(source) else { throw PlanError.sourceMissing(source.path) }
        let folder = destinationRoot.appendingPathComponent(name)
        if MediaFS.exists(folder) { throw PlanError.collision(name) }

        let isDir = MediaFS.isDirectory(source)
        let baseDir = isDir ? source : source.deletingLastPathComponent()
        let (allFiles, dirs): ([URL], [URL]) = isDir ? treeFiles(source) : {
            // A loose movie file brings only its own sidecars from the download root.
            let siblings = (try? MediaFS.children(baseDir)) ?? []
            return ([source] + siblings.filter { MediaFS.isFile($0) && isSidecar($0, of: source) != nil }, [])
        }()
        let videos = allFiles.filter { f in
            MediaFS.hasMediaExtension(f.lastPathComponent) &&
            !(MediaFS.relative(f.deletingLastPathComponent(), to: baseDir) ?? []).contains { extrasFolders.contains($0.casefolded) }
        }.sorted { $0.lastPathComponent.casefolded < $1.lastPathComponent.casefolded }
        guard !videos.isEmpty else { throw PlanError.nothingToMove("No movie video files were found in this download.") }

        var targets: [URL: URL] = [:]
        let quality = PyRegex(#"(2160p|4k|1080p|720p|480p|3d)"#, ignoreCase: true)
        for (i, video) in videos.enumerated() {
            let label = videos.count == 1 ? "" : (quality.search(EpisodeParser.stem(video.path))?.group(1)?.uppercased() ?? "Version \(i + 1)")
            let stem = label.isEmpty ? name : "\(name) - \(label)"
            let videoDir = folder.appendingPathComponents(MediaFS.relative(video.deletingLastPathComponent(), to: baseDir) ?? [])
            targets[video] = videoDir.appendingPathComponent(stem + ext(video))
            for f in allFiles where f.deletingLastPathComponent() == video.deletingLastPathComponent() && targets[f] == nil && !videos.contains(f) {
                if let suffix = isSidecar(f, of: video) {
                    targets[f] = videoDir.appendingPathComponent(stem + suffix + ext(f))
                }
            }
        }
        for f in allFiles where targets[f] == nil {
            targets[f] = folder.appendingPathComponents(MediaFS.relative(f, to: baseDir) ?? [f.lastPathComponent])
        }
        let steps = allFiles.map { MoveStep(source: $0, target: targets[$0]!) }
        let plan = MovePlan(title: name, steps: steps, cleanupDirectories: isDir ? dirs.map(\.path) : [])
        try validate(plan)
        return plan
    }

    // MARK: TV

    /// TV plan: `Show/Season NN/Show SxxEyy.ext` for every episode whose identity is not already in the library.
    /// - existingEpisodes: identities present across *all* duplicate roots of this series.
    /// - merging: when true, show-level extras that would collide are left in place instead of aborting.
    public static func tvPlan(sources: [URL], showFolder: URL, existingEpisodes: Set<EpisodeID>, boundaries: [String], merging: Bool) throws -> MovePlan {
        var files: [(URL, URL)] = []   // (file, its source root)
        var dirs: [URL] = []
        for s in sources {
            guard MediaFS.exists(s) else { throw PlanError.sourceMissing(s.path) }
            if MediaFS.isFile(s) {
                // A loose episode brings its own sidecars (subtitles, NFO) from the same folder.
                let parent = s.deletingLastPathComponent()
                files.append((s, parent))
                for sib in (try? MediaFS.children(parent)) ?? [] where MediaFS.isFile(sib) && isSidecar(sib, of: s) != nil
                    && !MediaFS.hasMediaExtension(sib.lastPathComponent) && !MediaFS.isDownloadMarker(sib.lastPathComponent)
                    && !files.contains(where: { $0.0 == sib }) {
                    files.append((sib, parent))
                }
            }
            else { let t = treeFiles(s); files += t.files.map { ($0, s) }; dirs += t.dirs }
        }
        guard !files.isEmpty else { throw PlanError.nothingToMove("No files were found in this TV show download.") }

        struct Record { let file: URL; let id: EpisodeID; let stem: String }
        var records: [Record] = []
        for (f, _) in files where MediaFS.hasMediaExtension(f.lastPathComponent) {
            guard let e = EpisodeParser.episodeNumber(f.path, boundaries: boundaries) else {
                throw PlanError.unidentifiedEpisode(f.lastPathComponent)
            }
            let s = EpisodeParser.season(f.path, boundaries: boundaries)
            records.append(Record(file: f, id: EpisodeID(season: s, episode: e), stem: "\(showFolder.lastPathComponent) \(EpisodeID(season: s, episode: e).code)"))
        }
        guard !records.isEmpty else { throw PlanError.nothingToMove("No recognizable TV episode files were found; nothing was moved.") }

        // Folders that held loose episodes are pruned too if they end up empty, but never a download root.
        let roots = Set(boundaries.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let looseParents = sources.filter(MediaFS.isFile).map { $0.deletingLastPathComponent().standardizedFileURL }
            .filter { !roots.contains($0.path) }
        var plan = MovePlan(title: showFolder.lastPathComponent, steps: [], cleanupDirectories: Array(Set((dirs + looseParents).map(\.path))))
        let duplicates = Set(records.filter { existingEpisodes.contains($0.id) }.map(\.file))
        plan.skippedDuplicateEpisodes = records.filter { duplicates.contains($0.file) }.map(\.id).sorted()
        for d in duplicates { plan.leftInPlace.append("\(d.lastPathComponent): episode already in the library") }

        for (f, root) in files {
            if duplicates.contains(f) { continue }
            let season = EpisodeParser.season(f.path, boundaries: boundaries)
            let seasonDir = showFolder.appendingPathComponent(String(format: "Season %02d", season))
            if let r = records.first(where: { $0.file == f }) {
                plan.steps.append(MoveStep(source: f, target: seasonDir.appendingPathComponent(r.stem + ext(f))))
                continue
            }
            // Sidecar of exactly one episode in the same season → same canonical basename.
            let owners = records.compactMap { r -> (Record, String)? in
                guard r.id.season == season, let suffix = isSidecar(f, of: r.file) else { return nil }
                return (r, suffix)
            }
            if let first = owners.first, duplicates.contains(first.0.file) {
                plan.leftInPlace.append("\(f.lastPathComponent): belongs to an episode already in the library")
                continue
            }
            let target: URL
            if owners.count == 1 {
                target = seasonDir.appendingPathComponent(owners[0].0.stem + owners[0].1 + ext(f))
            } else {
                let rel = MediaFS.relative(f.deletingLastPathComponent(), to: root) ?? []
                let tail = rel.filter { EpisodeParser.seasonFolderNumber($0) == nil }
                target = seasonDir.appendingPathComponents(tail).appendingPathComponent(f.lastPathComponent)
            }
            if merging && MediaFS.exists(target) {
                plan.leftInPlace.append("\(f.lastPathComponent): a same-name file already exists in the show folder")
                continue
            }
            plan.steps.append(MoveStep(source: f, target: target))
        }
        plan.episodeCount = records.count - duplicates.count
        if plan.episodeCount > 0 || !plan.steps.isEmpty { try validate(plan) }
        return plan
    }

    // MARK: Validation & execution

    public static func validate(_ plan: MovePlan) throws {
        var seen = Set<String>()
        for step in plan.steps {
            guard MediaFS.exists(step.sourceURL) else { throw PlanError.sourceMissing(step.source) }
            if !seen.insert(step.target.casefolded).inserted { throw PlanError.collision(step.targetURL.lastPathComponent) }
            if step.source != step.target && MediaFS.exists(step.targetURL) { throw PlanError.collision(step.targetURL.lastPathComponent) }
        }
    }

    /// Validate again, move every step (journaled), verify sizes, roll back on failure, then prune empty source folders.
    public static func execute(_ plan: MovePlan, journal: MoveJournal?) throws {
        try validate(plan)
        let fm = FileManager.default
        try journal?.begin(plan)
        var completed: [(MoveStep, Int64)] = []
        var createdDirs: [URL] = []
        do {
            for (index, step) in plan.steps.enumerated() where step.source != step.target {
                let parent = step.targetURL.deletingLastPathComponent()
                if !MediaFS.exists(parent) {
                    var chain: [URL] = []
                    var p = parent
                    while !MediaFS.exists(p) { chain.append(p); p = p.deletingLastPathComponent() }
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    createdDirs.append(contentsOf: chain)
                }
                let size = MediaFS.stat(step.sourceURL)?.size ?? -1
                // moveItem never replaces an existing target; a race fails here instead of overwriting.
                try fm.moveItem(at: step.sourceURL, to: step.targetURL)
                guard MediaFS.stat(step.targetURL)?.size == size else {
                    throw PlanError.nothingToMove("Moved file \(step.targetURL.lastPathComponent) failed size verification.")
                }
                completed.append((step, size))
                try journal?.stepCompleted(planID: plan.id, index: index)
            }
        } catch {
            for (step, _) in completed.reversed() where !MediaFS.exists(step.sourceURL) {
                try? fm.createDirectory(at: step.sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: step.targetURL, to: step.sourceURL)
            }
            for dir in createdDirs.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) { _ = rmdir(dir.path) }
            try? journal?.finish(planID: plan.id, succeeded: false, note: error.localizedDescription)
            throw error
        }
        for dir in plan.cleanupDirectories.sorted(by: { $0.split(separator: "/").count > $1.split(separator: "/").count }) {
            _ = rmdir(dir)   // fails harmlessly on any non-empty folder
        }
        try? journal?.finish(planID: plan.id, succeeded: true, note: "")
    }
}

extension URL {
    func appendingPathComponents(_ parts: [String]) -> URL {
        parts.reduce(self) { $0.appendingPathComponent($1) }
    }
}
