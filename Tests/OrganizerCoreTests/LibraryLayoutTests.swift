import Foundation
import Testing
@testable import OrganizerCore

/// Emby set up with one Movies and one TV Shows library instead of the six category libraries.
@Suite struct LibraryLayoutTests {
    static let downloads = [
        "The.Bear.S01E02.1080p.mkv",
        "Inception.2010.1080p.BluRay/Inception.2010.1080p.BluRay.mkv",
        "流浪地球2 (2023)/流浪地球2 (2023).mkv",
        "Bluey (2018) 儿童/Season 01/Bluey S01E03.mkv",
    ]
    static let library = ["foreign-tv": ["The Bear (2022)/Season 01/The Bear S01E01.mkv"]]

    @Test func sharedFoldersInCategoryLayoutStillMergeNewEpisodes() throws {
        let tree = try Fixture.Tree(sources: ["quark": Self.downloads], library: Self.library)
        let movies = tree.url("library/foreign-movies").path, tv = tree.url("library/foreign-tv").path
        tree.config.destinations = tree.config.destinations.map { var d = $0; d.path = d.kind == .movies ? movies : tv; return d }
        #expect(tree.config.problems.isEmpty)
        let o = try tree.organizer()
        o.scan()
        // Before the fix this episode went to review: the show was indexed once per slot and looked ambiguous.
        #expect(tree.files(under: "library/foreign-tv").contains { $0.hasPrefix("The Bear (2022)/Season 01/") && $0.contains("S01E02") })
        #expect(!o.store.queue().contains { $0.name.contains("Bear") })
    }

    @Test func simpleLayoutSortsOnlyByMovieOrTV() throws {
        let tree = try Fixture.Tree(sources: ["quark": Self.downloads], library: Self.library)
        tree.config.setLayout(.simple)
        tree.config.destinations = tree.config.destinations.map {
            var d = $0; d.path = tree.url(d.kind == .movies ? "library/foreign-movies" : "library/foreign-tv").path; return d
        }
        #expect(tree.config.destinations.map(\.id) == ["movies", "tv"])
        #expect(tree.config.problems.isEmpty)
        let o = try tree.organizer()
        o.scan()

        let tv = tree.files(under: "library/foreign-tv"), movies = tree.files(under: "library/foreign-movies")
        #expect(tv.contains { $0.hasPrefix("The Bear (2022)/") && $0.contains("S01E02") })
        #expect(tv.contains { $0.hasPrefix("Bluey/Season 01/") }, "Media Scout's 儿童 tag maps onto the one TV library")
        #expect(movies.contains("Inception (2010)/Inception (2010).mkv"))
        // The Chinese film was held only for its unsure category in the category layout; here it is organized.
        #expect(movies.contains { $0.hasPrefix("流浪地球2 (2023)/") })
        #expect(o.store.queue().isEmpty)
    }

    @Test func reviewSuggestionsUseTheSimpleLibraryIDs() throws {
        let tree = try Fixture.Tree(sources: ["quark": ["Some Unknown Thing.mkv"]], library: [:])
        tree.config.setLayout(.simple)
        tree.config.destinations = tree.config.destinations.map {
            var d = $0; d.path = tree.url(d.kind == .movies ? "library/foreign-movies" : "library/foreign-tv").path; return d
        }
        let o = try tree.organizer()
        o.scan()
        for item in o.store.queue() {
            for g in item.guesses { #expect(["movies", "tv"].contains(g.destination)) }
        }
    }

    @Test func switchingLayoutsCarriesFoldersOver() {
        var c = AppConfig.starter
        c.destinations = c.destinations.map { var d = $0; d.path = d.kind == .movies ? "/m/\(d.id)" : "/t/\(d.id)"; return d }
        c.setLayout(.simple)
        #expect(c.layout == .simple && c.destinations.map(\.path) == ["/m/chinese-movies", "/t/chinese-tv"])
        c.setLayout(.categories)
        #expect(c.destinations.count == 6)
        #expect(c.movieDestinations.allSatisfy { $0.path == "/m/chinese-movies" })
        #expect(c.tvDestinations.allSatisfy { $0.path == "/t/chinese-tv" })
    }

    @Test func moviesAndTVMustNotShareAFolder() {
        var c = AppConfig.starter
        c.sources[0].path = "/Volumes/Media/Downloads/Quark"
        c.setLayout(.simple)
        c.destinations = c.destinations.map { var d = $0; d.path = "/Volumes/Media/Library"; return d }
        #expect(c.problems.contains { $0.contains("Movies and TV shows need separate folders") })
    }

    @Test func oldSettingsWithoutLayoutLoadAsCategories() throws {
        let old = #"{"sources":[{"id":"quark","name":"Q","path":"/q","skipWhileSyncing":false}],"destinations":[],"embyURL":"http://emby:8096"}"#
        let c = try JSONDecoder().decode(AppConfig.self, from: Data(old.utf8))
        #expect(c.layout == .categories)
        let round = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode({ var s = c; s.setLayout(.simple); return s }()))
        #expect(round.layout == .simple)
    }
}
