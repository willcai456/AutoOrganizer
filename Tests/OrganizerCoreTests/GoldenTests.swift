import Foundation
import Testing
@testable import OrganizerCore

/// Parity with the legacy Python organizer, recorded by Tools/make_goldens.py.
/// Every intentional difference is listed explicitly with its new expected value.
@Suite struct GoldenTests {
    let goldens: [String: Any]
    init() throws { goldens = try Fixture.json("goldens.json") }

    static let episodeFixes: [String: [Any]?] = [
        "Downloads/庆余年/第2季/第3集.mp4": ["庆余年", 2, 3],            // bare 第N集 + season folder
        "Quark/Breaking_Bad_S05E16_Felina.mkv": ["Breaking Bad", 5, 16], // SxxEyy followed by _
        "Quark/漫长的季节/S01E05.mkv": ["漫长的季节", 1, 5],              // marker-only filename
        "Quark/漫长的季节/Season 1/S01E06.mkv": ["漫长的季节", 1, 6],
        "Quark/[Group] Frieren S01E12 [1080p WEB-DL].mkv": ["Frieren", 1, 12], // leading group tag
    ]

    @Test func episodeParsing() {
        let expected = goldens["episodes"] as! [String: Any]
        for (path, golden) in expected {
            let want: [Any]? = Self.episodeFixes[path] ?? (golden as? [Any])
            let got = EpisodeParser.parse(path)
            if let want {
                #expect(got?.title == want[0] as? String, "\(path)")
                #expect(got?.season == want[1] as? Int, "\(path)")
                #expect(got?.episode == want[2] as? Int, "\(path)")
            } else {
                #expect(got == nil, "\(path) → \(String(describing: got))")
            }
        }
    }

    @Test func seasonFolders() {
        for (name, golden) in goldens["season_folders"] as! [String: Any] {
            #expect(EpisodeParser.seasonFolderNumber(name) == golden as? Int, "\(name)")
        }
    }

    @Test func cleanTitles() {
        for (name, golden) in goldens["clean_titles"] as! [String: String] {
            #expect(EpisodeParser.cleanShowTitle(name) == golden, "\(name)")
        }
    }

    @Test func episodeNumbers() {
        for (name, golden) in goldens["episode_numbers"] as! [String: Any] {
            #expect(EpisodeParser.episodeNumber(name) == golden as? Int, "\(name)")
        }
    }

    static let movieNameFixes: [String: (String, [(Script, String)])] = [
        "流浪地球2 The Wandering Earth II 2023 4K 国语": ("2023", [(.han, "流浪地球2"), (.latin, "The Wandering Earth II")]),
        "Amélie.2001.1080p": ("2001", [(.latin, "Amélie")]),
    ]

    @Test func movieNameEvidence() {
        for (name, golden) in goldens["movie_names"] as! [String: [String: Any]] {
            let (year, runs) = MovieGuesser.nameEvidence(name)
            let want: (String, [(Script, String)])
            if let fix = Self.movieNameFixes[name] { want = fix } else {
                let r = (golden["runs"] as! [[String]]).map { (Script(rawValue: $0[0])!, $0[1]) }
                want = (golden["year"] as! String, r)
            }
            #expect(year == want.0, "\(name)")
            #expect(runs.map(\.script) == want.1.map(\.0), "\(name)")
            #expect(runs.map(\.title) == want.1.map(\.1), "\(name)")
        }
    }

    /// Queue items whose legacy output changes because of the fixes above.
    static let queueFixes: [String: [String: Any]] = [
        // Loose root episodes are no longer hidden by an unrelated active download in the same source.
        "The Bear": ["path": "sources/baidu-manual/The.Bear.S02E06.mkv", "paths": 3, "episode_count": 3],
        // A folder of 第NN集 files is a show, not a movie named "01".
        "繁花": ["review_type": "tv", "episode_count": 2, "guess": "繁花"],
        "流浪地球2 (2023)": ["guess": "The Wandering Earth II (2023)"],
    ]

    @Test func queueParity() throws {
        let tree = try Fixture.Tree(fixture: "tree.json")
        let config = tree.config
        let boundaries = config.sources.map(\.path)
        let movie = MovieGuesser(config: config, audioLanguages: { _ in [] })
        let tv = TVGuesser(config: config, library: TVLibraryIndex.build(config: config))
        func guesses(_ item: QueueItem) -> [Guess] {
            item.reviewType == .tv ? tv.baseSuggestions(for: item) : movie.suggestions(for: item)
        }
        var queue: [QueueItem] = []
        for source in config.sources {
            for unit in Discovery.discoverUnits(root: source.url, boundaries: boundaries) where !Discovery.isActive(unit, sourceRoot: source.url) {
                var item = QueueItem(id: Discovery.unitID(unit.members), name: unit.name, path: unit.path.path, paths: unit.paths.map(\.path),
                                     sources: [source.id], size: 0, modified: Date(),
                                     reviewType: (unit.episodeCount > 0 || unit.seriesEvidence != nil) ? .tv : .movie,
                                     episodeCount: unit.episodeCount, reason: "", guesses: [])
                item.guesses = guesses(item)
                queue.append(item)
            }
        }
        queue = Discovery.groupQueuedEpisodes(queue, boundaries: boundaries, makeGuesses: guesses).0

        let golden = goldens["queue"] as! [[String: Any]]
        #expect(queue.count == golden.count, "queue size: \(queue.map(\.name))")
        for g in golden {
            let name = g["name"] as! String
            let fix = Self.queueFixes[name] ?? [:]
            let matches = queue.filter { $0.name == name }
            #expect(matches.count == 1, "\(name): \(matches.count) items")
            guard let item = matches.first else { continue }
            #expect(tree.rel(item.path) == (fix["path"] as? String ?? g["path"] as! String), "\(name) path")
            #expect(item.paths.count == (fix["paths"] as? Int ?? (g["paths"] as! [String]).count), "\(name) paths")
            #expect(item.reviewType.rawValue == (fix["review_type"] as? String ?? g["review_type"] as! String), "\(name) type")
            #expect(item.episodeCount == (fix["episode_count"] as? Int ?? g["episode_count"] as! Int), "\(name) episodes")
            let gg = (g["guesses"] as! [[String: Any]])[0]
            let first = item.guesses.first
            #expect(first?.name == (fix["guess"] as? String ?? gg["name"] as! String), "\(name) guess")
            if fix.isEmpty {
                #expect(first?.destination == gg["destination"] as? String, "\(name) destination")
                #expect(first?.titleConfidence == gg["title_confidence"] as? Int, "\(name) title confidence")
                #expect(first?.destinationConfidence == gg["destination_confidence"] as? Int, "\(name) category confidence")
                #expect(first?.reason == gg["reason"] as? String, "\(name) reason")
            }
        }
    }
}
