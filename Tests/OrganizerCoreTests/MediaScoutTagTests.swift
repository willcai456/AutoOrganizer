import Foundation
import Testing
@testable import OrganizerCore

/// Folder names Media Scout saves to Quark (see FireFly QuarkNames): the category comes from TMDb and is
/// written after the year, so it never becomes part of the title.
struct MediaScoutTagTests {
    private func setup() throws -> (URL, AppConfig) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ms-tag-\(UUID().uuidString)")
        let lib = root.appendingPathComponent("lib")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        let config = AppConfig(sources: [SourceFolder(id: "quark", name: "Quark", path: root.appendingPathComponent("src").path)],
                               destinations: [
                                Destination(id: "chinese-movies", name: "Chinese Movies", kind: .movies, group: "Chinese", path: lib.appendingPathComponent("cm").path),
                                Destination(id: "foreign-movies", name: "Foreign Movies", kind: .movies, group: "Foreign", path: lib.appendingPathComponent("fm").path),
                                Destination(id: "kids-movies", name: "Kids Movies", kind: .movies, group: "Kids", path: lib.appendingPathComponent("km").path),
                                Destination(id: "chinese-tv", name: "Chinese TV Shows", kind: .tvShows, group: "Chinese", path: lib.appendingPathComponent("ct").path),
                                Destination(id: "foreign-tv", name: "Foreign TV Shows", kind: .tvShows, group: "Foreign", path: lib.appendingPathComponent("ft").path),
                                Destination(id: "kids-tv", name: "Kids TV Shows", kind: .tvShows, group: "Kids", path: lib.appendingPathComponent("kt").path),
                               ])
        return (root, config)
    }

    private func item(_ root: URL, _ folder: String, files: [String], tv: Bool) throws -> QueueItem {
        let dir = root.appendingPathComponent("src").appendingPathComponent(folder)
        for f in files {
            let file = dir.appendingPathComponent(f)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: Data(count: 10))
        }
        return QueueItem(id: folder, name: folder, path: dir.path, paths: [], sources: ["quark"], size: 0, modified: Date(),
                         reviewType: tv ? .tv : .movie, episodeCount: tv ? files.count : 0, reason: "", guesses: [])
    }

    @Test(arguments: [
        ("Bluey (2018) 儿童", "Bluey", "kids-tv"),
        ("繁花 (2023) 华语", "繁花", "chinese-tv"),
        ("Black Mirror (2011) 外语", "Black Mirror", "foreign-tv"),
    ])
    func showTagSetsCategory(folder: String, show: String, destination: String) throws {
        let (root, config) = try setup()
        let tv = TVGuesser(config: config, library: TVLibraryIndex.build(config: config))
        let g = tv.baseSuggestions(for: try item(root, folder, files: ["Season 01/\(show) S01E01.mkv", "Season 01/\(show) S01E02.mkv"], tv: true))
        #expect(g.first?.name == show)
        #expect(g.first?.destination == destination)
        #expect(g.first.map { $0.passes(threshold: config.autoOrganizeThreshold) } == true)
    }

    @Test func untaggedShowKeepsOldGuess() throws {
        let (root, config) = try setup()
        let tv = TVGuesser(config: config, library: TVLibraryIndex.build(config: config))
        let g = tv.baseSuggestions(for: try item(root, "Black Mirror (2011)", files: ["Season 01/Black Mirror S01E01.mkv"], tv: true))
        #expect(g.first?.destination == "foreign-tv")
        #expect(g.first?.destinationConfidence == 62)
    }

    @Test(arguments: [
        ("ParaNorman (2012) 儿童电影", "ParaNorman (2012).mkv", "ParaNorman (2012)", "kids-movies"),
        ("Oppenheimer (2023)", "Oppenheimer (2023).mkv", "Oppenheimer (2023)", "foreign-movies"),
        ("流浪地球 (2019) 华语电影", "流浪地球 (2019).mkv", "流浪地球 (2019)", "chinese-movies"),
    ])
    func movieNamesFromMediaScoutOrganizeOnTheirOwn(folder: String, file: String, name: String, destination: String) throws {
        let (root, config) = try setup()
        let movie = MovieGuesser(config: config, audioLanguages: { _ in [] })
        let g = movie.suggestions(for: try item(root, folder, files: [file], tv: false))
        #expect(g.first?.name == name)
        #expect(g.first?.destination == destination)
        #expect(g.first.map { $0.passes(threshold: config.autoOrganizeThreshold) } == true)
    }
}
