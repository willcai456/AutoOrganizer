import Foundation
import Testing
@testable import OrganizerCore

@Suite struct SourceConfigTests {
    /// An example layout with every folder chosen (generic paths, not a real machine).
    static var sample: AppConfig {
        var c = AppConfig.starter
        c.sources = [
            SourceFolder(id: "quark", name: "Quark downloads", path: "/Volumes/Media/Downloads/Quark"),
            SourceFolder(id: "baidu-manual", name: "Baidu manual downloads", path: "/Volumes/Media/Downloads/Baidu"),
        ]
        c.destinations = c.destinations.map { var d = $0; d.path = "/Volumes/Media/Library/\(d.name)"; return d }
        return c
    }

    @Test func freshInstallHasNoPresetFoldersAndNeedsSetup() {
        let c = AppConfig.starter
        #expect(c.sources.allSatisfy { $0.path.isEmpty } && c.destinations.allSatisfy { $0.path.isEmpty })
        #expect(c.needsSetup)
        #expect(c.problems.contains { $0.contains("Quark downloads") && $0.contains("full folder path") })
        #expect(c.problems.contains { $0.contains("Kids TV Shows") })
        // Empty paths are not reported as "inside each other".
        #expect(!c.problems.contains { $0.contains("inside each other") })
    }

    @Test func sampleLayoutIsValid() {
        #expect(Self.sample.problems.isEmpty && !Self.sample.needsSetup)
    }

    @Test func scanDoesNothingBeforeSetup() throws {
        let store = try Store(url: FileManager.default.temporaryDirectory.appendingPathComponent("aotest-\(UUID().uuidString).sqlite"))
        let o = Organizer(store: store, config: AppConfig.starter)
        let s = o.scan()
        #expect(s.discovered == 0 && s.sources.isEmpty)
    }

    @Test func addSourceGetsUniqueIdAndSavedConfigRoundTrips() throws {
        var c = Self.sample
        let a = c.addSource(name: "FireFly hand-off", path: "/Volumes/Media/Downloads/FireFly")
        let b = c.addSource()
        #expect(a.id != b.id && !["quark", "baidu-manual"].contains(a.id))
        c.sources.removeAll { $0.id == b.id }
        #expect(c.problems.isEmpty)

        let data = try JSONEncoder().encode(c)
        let back = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(back.sources.map(\.path).contains("/Volumes/Media/Downloads/FireFly"))
    }

    @Test func quarkSourceCannotBeRemoved() {
        let c = Self.sample
        #expect(!c.canRemoveSource(id: "quark"))
        #expect(c.canRemoveSource(id: "baidu-manual"))
        var moved = c
        moved.quark.downloadSourceID = "baidu-manual"
        #expect(moved.canRemoveSource(id: "quark"))
    }

    @Test func overlappingOrIncompleteSourcesAreRejected() throws {
        var c = Self.sample
        c.addSource(name: "Inside Quark", path: "/Volumes/Media/Downloads/Quark/FireFly/")
        c.addSource(name: "Library", path: "/Volumes/Media/Library")
        c.addSource(name: "Blank", path: "")
        let problems = c.problems
        #expect(problems.contains { $0.contains("Inside Quark") && $0.contains("Quark downloads") })
        #expect(problems.contains { $0.contains("“Library”") && $0.contains("library") })
        #expect(problems.contains { $0.contains("“Blank”") && $0.contains("full folder path") })

        var noQuark = Self.sample
        noQuark.sources.removeAll { $0.id == "quark" }
        #expect(noQuark.problems.contains { $0.contains("Quark") })

        // A sibling folder with a shared prefix is not "inside".
        var sibling = Self.sample
        sibling.addSource(name: "Quark2", path: "/Volumes/Media/Downloads/Quark2")
        #expect(sibling.problems.isEmpty)
    }

    @Test func organizerRefusesInvalidConfigAndKeepsTheOldOne() throws {
        let tree = try Fixture.Tree(fixture: "tree.json")
        let o = try tree.organizer()
        var bad = o.config
        bad.addSource(name: "Blank", path: "")
        #expect(throws: ConfigError.self) { try o.updateConfig(bad) }
        #expect(!o.config.sources.contains { $0.name == "Blank" })

        var good = o.config
        let inbox = tree.root.appendingPathComponent("sources/firefly")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        good.addSource(name: "FireFly hand-off", path: inbox.path)
        try o.updateConfig(good)
        #expect(o.store.loadConfig()?.sources.contains { $0.path == inbox.path } == true)
    }

    @Test func scanPicksUpMoviesFromAnAddedSource() throws {
        let tree = try Fixture.Tree(fixture: "tree.json")
        let o = try tree.organizer()
        let inbox = tree.root.appendingPathComponent("sources/firefly")
        let release = inbox.appendingPathComponent("Heat.1995.1080p.BluRay")
        try FileManager.default.createDirectory(at: release, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -3600)
        let video = release.appendingPathComponent("Heat.1995.1080p.BluRay.mkv")
        FileManager.default.createFile(atPath: video.path, contents: Data(count: 1024))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: video.path)
        var c = o.config
        c.addSource(name: "FireFly hand-off", path: inbox.path)
        c.downloadSettleMinutes = 0
        try o.updateConfig(c)

        let summary = o.scan()
        #expect(summary.sources.contains { $0.source.name == "FireFly hand-off" && $0.state == .scanned && $0.discovered >= 1 })
        let found = o.store.queue().contains { $0.path.hasPrefix(inbox.path) }
            || tree.exists("library/foreign-movies/Heat (1995)/Heat (1995).mkv")
        #expect(found)
    }
}
