import Foundation

public enum Script: String, Codable, Sendable { case han, latin }

public struct TitleRun: Hashable, Sendable {
    public var script: Script
    public var title: String
}

/// Offline movie title/year/category guesser ported from `movie_review_suggestions`.
///
/// Intentional fixes over the legacy rules:
/// - Digits written directly after Chinese characters stay with that title (`流浪地球2`, not `2 The Wandering Earth`).
/// - Accented Latin letters are part of a Latin title (`Amélie`, not `Am lie`).
public struct MovieGuesser: Sendable {
    public var config: AppConfig
    /// Audio-language reader; injectable so tests and offline runs do not need ffprobe.
    public var audioLanguages: @Sendable ([URL]) -> Set<String>
    /// Movie-library folder index, built once per scan and shared by every lookup.
    public var library: MovieLibraryIndex

    public init(config: AppConfig, library: MovieLibraryIndex? = nil, audioLanguages: (@Sendable ([URL]) -> Set<String>)? = nil) {
        self.config = config
        self.library = library ?? MovieLibraryIndex.build(config: config)
        let ffprobe = config.ffprobePath
        self.audioLanguages = audioLanguages ?? { FFProbe.audioLanguages($0, ffprobePath: ffprobe) }
    }

    static let qualitySuffix = PyRegex(#"(?:[._ -]+)(?:2160p|1080p|720p|480p|4k|uhd|web[- .]?dl|webrip|bluray|blu[- .]?ray|bdrip|hdtv|hdr10?|dv|dovi|hevc|x26[45]|h26[45]|10bit|8bit|aac|dts|truehd|atmos|ddp?\d(?:\.\d)?|remux|proper|repack)(?:[._ -].*)?$"#, ignoreCase: true)
    public static let year = PyRegex(#"(?<!\d)(19\d{2}|20\d{2})(?!\d)"#)
    static let packSuffix = PyRegex(#"\s+(?:更新|合集|全集|全季)$"#, ignoreCase: true)
    static let token = PyRegex(#"[\x{3400}-\x{9fff}]+|[\p{Script=Latin}][\p{Script=Latin}0-9']*|\d+"#)
    static let wrappers = " ._-()（）[]【】"
    static let chineseOriginTerms = ["国产", "中国电影", "大陆电影", "港产片", "香港电影", "台湾电影", "华语电影"]
    static let chineseAudioTerms = ["国语", "粤语", "普通话", "华语配音", "中文配音", "国配", "粤配", "汉语原声"]
    static let foreignAudioTerms = ["英语原声", "英文原声", "日语原声", "日文原声", "韩语原声", "法语原声", "德语原声"]
    static let kidsPattern = PyRegex(#"(?:\bkids?\b|\bfamily[ ._-]+(?:film|movie)\b|\bchildren['’]?s[ ._-]+(?:film|movie)\b|儿童片|儿童电影|少儿片|少儿电影|幼儿片|亲子电影)"#, ignoreCase: true)
    static let chineseAudioCodes: Set<String> = ["zh", "zho", "chi", "cmn", "yue", "zh-cn", "zh-tw", "zh-hans", "zh-hant"]

    /// Year plus distinct Chinese/Latin title runs from a file stem or folder name.
    public static func nameEvidence(_ rawName: String) -> (year: String, runs: [TitleRun]) {
        var raw = packSuffix.sub("", in: rawName).trimmed
        raw = qualitySuffix.sub("", in: raw).stripping(wrappers)
        let ym = year.search(raw)
        let y = ym?.group(1) ?? ""
        var titlePart = ym.map { $0.prefix } ?? raw
        titlePart = titlePart.stripping(wrappers)

        let ns = titlePart as NSString
        let matches = token.regex.matches(in: titlePart, range: NSRange(location: 0, length: ns.length))
        var runs: [TitleRun] = []
        var current: [String] = []
        var currentScript: Script?
        var previousEnd = -1
        for m in matches {
            let tok = ns.substring(with: m.range)
            let isDigits = tok.allSatisfy(\.isNumber)
            // Fix: digits glued to a Han run (no separator) belong to that title.
            if isDigits, currentScript == .han, m.range.location == previousEnd, !current.isEmpty {
                current[current.count - 1] += tok
                previousEnd = m.range.location + m.range.length
                continue
            }
            let script: Script = tok.containsHan ? .han : .latin
            if !current.isEmpty, script != currentScript {
                runs.append(TitleRun(script: currentScript!, title: current.joined(separator: " ")))
                current = []
            }
            currentScript = script
            current.append(tok)
            previousEnd = m.range.location + m.range.length
        }
        if !current.isEmpty, let s = currentScript { runs.append(TitleRun(script: s, title: current.joined(separator: " "))) }
        return (y, runs.map { TitleRun(script: $0.script, title: $0.title.collapsedWhitespace) }.filter { !$0.title.trimmed.isEmpty })
    }

    static func evidenceName(_ url: URL) -> String {
        MediaFS.isFile(url) ? EpisodeParser.stem(url.path) : url.lastPathComponent
    }

    public static func aliasKey(_ value: String) -> String {
        PyRegex(#"[^\w\x{3400}-\x{9fff}]+"#).sub("", in: value).casefolded
    }

    public struct LibraryMatch: Sendable {
        public var destination: Destination
        public var folderName: String
        public var year: String
    }

    /// Exact title/year folder matches across all movie destinations.
    public func libraryMatches(aliases: [String], year: String) -> [LibraryMatch] {
        let keys = Set(aliases.filter { !$0.isEmpty }.map(Self.aliasKey))
        guard !keys.isEmpty else { return [] }
        var seen = Set<Int>()
        var results: [LibraryMatch] = []
        for key in keys {
            for i in library.byKey[key] ?? [] where seen.insert(i).inserted {
                let e = library.entries[i]
                let sameYear = (!year.isEmpty && !e.year.isEmpty && year == e.year) || (year.isEmpty && e.year.isEmpty)
                if sameYear { results.append(LibraryMatch(destination: e.destination, folderName: e.folderName, year: e.year)) }
            }
        }
        return results.sorted { ($0.destination.id, $0.folderName) < ($1.destination.id, $1.folderName) }
    }

    final class Vote {
        let name: String; let script: Script; var score = 0; var sources = Set<String>(); let order: Int
        init(name: String, script: Script, order: Int) { self.name = name; self.script = script; self.order = order }
    }

    public func suggestions(for item: QueueItem) -> [Guess] {
        let paths = item.sourceURLs
        guard let folder = paths.first else { return [] }
        let media = Array(Set(paths.flatMap(MediaFS.mediaFilesBelow))).sorted { $0.path.casefolded < $1.path.casefolded }
        let evidence = [folder] + media

        var votes: [String: Vote] = [:]
        var voteOrder: [String] = []
        var years: [String: Int] = [:]
        var yearOrder: [String] = []
        for path in evidence {
            // A loose movie file is both "folder" and video evidence; legacy counts it as folder evidence each time.
            let isFolder = path == folder
            let (y, runs) = Self.nameEvidence(Self.evidenceName(path))
            if !y.isEmpty {
                if years[y] == nil { yearOrder.append(y) }
                years[y, default: 0] += isFolder ? 2 : 1
            }
            for run in runs {
                let key = run.title.collapsedWhitespace.casefolded
                guard key.count >= 2 else { continue }
                let vote: Vote
                if let v = votes[key] { vote = v } else {
                    vote = Vote(name: run.title, script: run.script, order: voteOrder.count)
                    votes[key] = vote; voteOrder.append(key)
                }
                vote.score += isFolder ? 2 : 1
                vote.sources.insert(isFolder ? "folder" : "video filename")
            }
        }
        guard !votes.isEmpty else { return [] }

        var year = ""
        var bestCount = -1
        for y in yearOrder where years[y]! > bestCount { year = y; bestCount = years[y]! }

        // Stable descending sort by (score, latin, length), ties keep first-seen order.
        let ranked = voteOrder.map { votes[$0]! }.sorted { a, b in
            let ka = (a.score, a.script == .latin ? 1 : 0, a.name.count), kb = (b.score, b.script == .latin ? 1 : 0, b.name.count)
            return ka != kb ? ka > kb : a.order < b.order
        }
        let latinCandidates = ranked.filter { $0.script == .latin && $0.sources.contains("video filename") }
        let hanCandidates = ranked.filter { $0.script == .han }
        let primary = (!latinCandidates.isEmpty && !hanCandidates.isEmpty) ? latinCandidates[0] : ranked[0]
        let title = primary.name
        let aliases = Array(Set(ranked.map(\.name))).sorted()
        let mediaTitles = ranked.filter { $0.sources.contains("video filename") }
        var titleConfidence = (!year.isEmpty && !mediaTitles.isEmpty) ? 94 : (!year.isEmpty ? 84 : 68)
        var variants: [Script: Set<String>] = [:]
        for c in mediaTitles { variants[c.script, default: []].insert(c.name.casefolded) }
        if variants.values.contains(where: { $0.count > 1 }) { titleConfidence = min(titleConfidence, 72) }

        let allNames = evidence.map(\.lastPathComponent).joined(separator: " ").casefolded
        let audio = audioLanguages(media)
        let hasHan = ranked.contains { $0.script == .han }
        let hasLatin = ranked.contains { $0.script == .latin }
        let explicitKids = Self.kidsPattern.matches(allNames)
        let chineseOrigin = Self.chineseOriginTerms.contains { allNames.contains($0) }
        let explicitChineseAudio = Self.chineseAudioTerms.contains { allNames.contains($0) }
        let explicitForeignAudio = Self.foreignAudioTerms.contains { allNames.contains($0) }
        let chineseAudio = audio.contains { Self.chineseAudioCodes.contains($0) }
        let nonChineseAudio = audio.contains { !Self.chineseAudioCodes.contains($0) && $0 != "unknown" }
        let audioComplete = !audio.isEmpty && !audio.contains("unknown")
        let byPrimary = primary.script == .latin ? "foreign-movies" : "chinese-movies"

        var destination: String, destConfidence: Int, categoryReason: String
        if explicitKids {
            (destination, destConfidence, categoryReason) = ("kids-movies", 92, "Explicit kids/children wording in the source name.")
        } else if chineseOrigin {
            (destination, destConfidence, categoryReason) = ("chinese-movies", 94, "Explicit Chinese production/origin wording in the source name.")
        } else if explicitChineseAudio && !explicitForeignAudio {
            (destination, destConfidence, categoryReason) = ("chinese-movies", 88, "Explicit Chinese audio-language wording in the source name.")
        } else if explicitForeignAudio && !explicitChineseAudio {
            (destination, destConfidence, categoryReason) = ("foreign-movies", 88, "Explicit non-Chinese original-audio wording in the source name.")
        } else if explicitChineseAudio && explicitForeignAudio {
            (destination, destConfidence, categoryReason) = (byPrimary, 72, "The source name indicates both Chinese and non-Chinese audio; category remains uncertain.")
        } else if chineseAudio && !nonChineseAudio && audioComplete {
            (destination, destConfidence, categoryReason) = ("chinese-movies", 92, "Embedded audio-language metadata identifies Chinese audio.")
        } else if nonChineseAudio && !chineseAudio && audioComplete {
            (destination, destConfidence, categoryReason) = ("foreign-movies", 92, "Embedded audio-language metadata identifies non-Chinese audio.")
        } else if chineseAudio && nonChineseAudio {
            (destination, destConfidence, categoryReason) = (byPrimary, 72, "Audio tracks include both Chinese and non-Chinese; the original category is uncertain.")
        } else if hasHan && hasLatin {
            (destination, destConfidence, categoryReason) = (byPrimary, 72, "Bilingual title evidence found, but no embedded audio-language metadata confirms origin.")
        } else if hasHan {
            (destination, destConfidence, categoryReason) = ("chinese-movies", 62, "Chinese characters alone are weak category evidence; confirm Chinese vs. foreign.")
        } else {
            (destination, destConfidence, categoryReason) = ("foreign-movies", 74, "Latin-script title alone does not prove movie language or origin; confirm the category.")
        }

        let matches = libraryMatches(aliases: aliases, year: year)
        let matchDestinations = Set(matches.map(\.destination.id))
        if matchDestinations.count == 1, let m = matches.first {
            destination = m.destination.id
            destConfidence = max(destConfidence, 96)
            categoryReason = "An exact title/year match exists in \(m.destination.name)."
        }

        let rendered = year.isEmpty ? title : "\(title) (\(year))"
        let aliasNote = (!latinCandidates.isEmpty && !hanCandidates.isEmpty) ? " Chinese folder/title spelling also appears in the release name." : ""
        let yearNote = (!year.isEmpty && years.count == 1) ? "year agrees in the source names." : "year is missing or inconsistent."
        let reason = "\(categoryReason)\(aliasNote) Title candidates come from the containing folder and video filenames; \(yearNote)"
        return [Guess(name: rendered, destination: destination, titleConfidence: titleConfidence,
                      destinationConfidence: destConfidence, reason: reason, aliases: aliases)]
    }
}

public enum FFProbe {
    static let knownLanguages: Set<String> = ["zh", "zho", "chi", "cmn", "yue", "zh-cn", "zh-tw", "zh-hans", "zh-hant",
        "eng", "en", "en-us", "en-gb", "ja", "jpn", "ko", "kor", "fr", "fra", "fre", "de", "deu", "ger", "es", "spa", "it", "ita", "ru", "rus"]

    public static func locate(_ configured: String?) -> String? {
        let candidates = [configured, "/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Embedded audio-language tags of the first media file. Never requires network access; empty on any failure.
    public static func audioLanguages(_ media: [URL], ffprobePath: String?) -> Set<String> {
        guard let tool = locate(ffprobePath), let first = media.first else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-v", "error", "-select_streams", "a", "-show_entries", "stream_tags=language", "-of", "json", first.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let deadline = Date().addingTimeInterval(6)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); return [] }
        guard process.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: pipe.fileHandleForReading.readDataToEndOfFile()) as? [String: Any],
              let streams = json["streams"] as? [[String: Any]] else { return [] }
        var result = Set<String>()
        let code = PyRegex(#"[a-z]{2,3}(?:-[a-z0-9]+)?"#)
        for stream in streams {
            let lang = (((stream["tags"] as? [String: Any])?["language"] as? String) ?? "").trimmed.casefolded
            if knownLanguages.contains(lang) { result.insert(lang) }
            else if code.fullMatch(lang), lang != "und", lang != "zxx" { result.insert(lang) }
            else { result.insert("unknown") }
        }
        return result
    }
}

/// Every movie folder across the movie libraries, keyed by normalized title alias.
public struct MovieLibraryIndex: Sendable {
    public struct Entry: Sendable { public var destination: Destination; public var folderName: String; public var year: String }
    public var entries: [Entry] = []
    public var byKey: [String: [Int]] = [:]

    public static func build(config: AppConfig) -> MovieLibraryIndex {
        var index = MovieLibraryIndex()
        for dest in config.uniqueFolders(config.movieDestinations) {
            for folder in MediaFS.childDirectories(dest.url) {
                let (year, runs) = MovieGuesser.nameEvidence(folder)
                index.entries.append(Entry(destination: dest, folderName: folder, year: year))
                for key in Set(runs.map { MovieGuesser.aliasKey($0.title) }) where !key.isEmpty {
                    index.byKey[key, default: []].append(index.entries.count - 1)
                }
            }
        }
        return index
    }
}
