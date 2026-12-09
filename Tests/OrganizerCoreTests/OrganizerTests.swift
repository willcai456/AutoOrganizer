import Foundation
import Testing
@testable import OrganizerCore

@Suite struct OrganizerTests {
    @Test func fullScanAutoOrganizesOnlyCleanCases() throws {
        let tree = try Fixture.Tree(fixture: "tree.json")
        let o = try tree.organizer()
        let summary = o.scan()

        // Clean movies moved with Emby names; sidecar follows its video.
        #expect(tree.exists("library/foreign-movies/The Dark Knight (2008)/The Dark Knight (2008).mkv"))
        #expect(tree.exists("library/foreign-movies/The Dark Knight (2008)/The Dark Knight (2008).srt"))
        #expect(!tree.exists("sources/quark/The.Dark.Knight.2008.1080p.BluRay.x264"))
        #expect(tree.exists("library/kids-movies/Spirited Away (2001)/Spirited Away (2001).mkv"))
        #expect(tree.exists("library/foreign-movies/Parasite (2019)/Parasite (2019).mkv"))
        #expect(tree.exists("library/chinese-movies/The Wandering Earth II (2023)/The Wandering Earth II (2023).mkv"))
        // Cuts kept separately with quality labels.
        #expect(tree.files(under: "library/foreign-movies/Movie Cuts (2015)") == ["Movie Cuts (2015) - 1080P.mkv", "Movie Cuts (2015) - 2160P.mkv"])

        let queue = o.store.queue()
        func item(_ name: String) -> QueueItem? { queue.first { $0.name == name } }
        // Second release of the same title/year is held, never merged.
        #expect(item("黑暗骑士 (2008)")?.blockedReason?.contains("same-title") == true)
        #expect(tree.exists("sources/quark/黑暗骑士 (2008)/黑暗骑士.The.Dark.Knight.2008.2160p.mkv"))
        // Existing library title → held for duplicate review.
        #expect(item("Inception.2010.mkv")?.blockedReason != nil)
        // Weak category evidence → review, untouched.
        #expect(item("黑色骑手 (2008)") != nil)
        #expect(item("Shogun") != nil)
        // Show folders in the Quark folder wait while Quark still has transfers in progress.
        #expect(item("Severance") == nil && item("漫长的季节") == nil && item("繁花") == nil)
        #expect(Set(summary.held).isSuperset(of: ["Severance", "漫长的季节", "繁花"]))

        // TV: merged into the canonical root of duplicate roots; only missing episodes added.
        #expect(tree.files(under: "library/foreign-tv/The Bear (2022)") ==
                ["Season 01/The Bear S01E01.mkv", "Season 02/The Bear (2022) S02E05.chs.srt",
                 "Season 02/The Bear (2022) S02E05.mkv", "Season 02/The Bear (2022) S02E06.mkv"])
        #expect(tree.exists("sources/quark/The.Bear.S02E04.1080p.mkv"), "duplicate episode stays in the download folder")
        #expect(tree.files(under: "library/foreign-tv/The Bear") == ["Season 02/The Bear S02E04.mkv"])
        // An emptied season folder is removed; the download root itself never is.
        #expect(tree.exists("sources/quark"))
        // A show folder in the Quark folder waits while Quark is still downloading anything,
        // because Quark only creates queued episode files when it starts them.
        #expect(item("Kids Show") == nil)
        #expect(summary.held.contains("Kids Show"))
        #expect(tree.exists("sources/quark/Kids Show/Kids.Show.S01E01.mkv"))

        // Active downloads stay out of review entirely.
        #expect(item("Downloading Movie (2024)") == nil && item("Partial Show") == nil)
        #expect(summary.autoMovies == 5)
        #expect(summary.autoEpisodes == 2)

        // Quark finishes everything → the next scan organizes the waiting show folders.
        try FileManager.default.removeItem(at: tree.url("sources/quark/Downloading Movie (2024)"))
        try FileManager.default.moveItem(at: tree.url("sources/quark/Partial Show/Partial.Show.S01E02.mkv.qkdownloading"),
                                         to: tree.url("sources/quark/Partial Show/Partial.Show.S01E02.mkv"))
        let second = o.scan()
        #expect(tree.exists("library/kids-tv/Kids Show/Season 01/Kids Show S01E01.mkv"))
        #expect(second.held.isEmpty)
        let after = o.store.queue()
        #expect(after.contains { $0.name == "Severance" } && after.contains { $0.name == "漫长的季节" } && after.contains { $0.name == "繁花" })
        #expect(o.store.queue().first { $0.name == "Partial Show" }?.episodeCount == 2, "both episodes, listed once")
    }

    @Test func showWaitsUntilEveryEpisodeIsFinished() throws {
        // Loose episodes of one show in a non-Quark folder; one still downloading beside them.
        let tree = try Fixture.Tree(sources: ["baidu-manual": ["Kids.Show.S01E01.mkv", "Kids.Show.S01E02.mkv", "Kids.Show.S01E03.mkv.downloading",
                                                               "Other.Show.S01E01.mkv"]], library: [:])
        let o = try tree.organizer()
        let first = o.scan()
        #expect(first.held.contains { $0.contains("Kids") })
        #expect(!tree.exists("library/kids-tv/Kids Show"))
        #expect(o.store.queue().contains { $0.name.contains("Other") }, "an unrelated show is not held")

        try FileManager.default.moveItem(at: tree.url("sources/baidu-manual/Kids.Show.S01E03.mkv.downloading"),
                                         to: tree.url("sources/baidu-manual/Kids.Show.S01E03.mkv"))
        o.scan()
        #expect(tree.files(under: "library/kids-tv/Kids Show") ==
                ["Season 01/Kids Show S01E01.mkv", "Season 01/Kids Show S01E02.mkv", "Season 01/Kids Show S01E03.mkv"])
    }

    @Test func freshFilesWaitToSettleAndCannotBeOrganizedByHand() throws {
        let tree = try Fixture.Tree(sources: ["baidu-manual": ["Severance/Season 1/Severance.S01E01.mkv"]], library: [:])
        tree.config.downloadSettleMinutes = 3
        let o = try tree.organizer()
        let s = o.scan()
        #expect(s.held == ["Severance"])
        #expect(o.store.queue().isEmpty)

        // Already queued, then a new episode lands: shown as waiting, and Organize refuses.
        tree.config.downloadSettleMinutes = 0
        let o2 = try tree.organizer()
        o2.scan()
        let item = try #require(o2.store.queue().first { $0.name == "Severance" })
        try Fixture.Tree.touch(tree.url("sources/baidu-manual/Severance/Season 1/Severance.S01E02.mkv"))
        try o2.updateConfig({ var c = o2.config; c.downloadSettleMinutes = 3; return c }())
        o2.scan()
        let queue = o2.store.queue()
        #expect(queue.count == 1)
        #expect(queue[0].blockedReason?.hasPrefix("Waiting:") == true)
        #expect(throws: (any Error).self) { try o2.resolve(itemID: queue[0].id, name: "Severance", destinationID: "foreign-tv") }
        _ = item
    }

    @Test func downloadingReportsAreMarkedFinished() throws {
        let tree = try Fixture.Tree(sources: [:], library: [:])
        let o = try tree.organizer()
        try o.store.addReport(Report(type: "Quark share check", detail: "Started and verified: X.", state: .downloading))
        #expect(o.store.downloadingReportCount() == 1)
        #expect(o.store.finishDownloadingReports(note: "Download finished by 10:00.") == 1)
        let r = o.store.reports()[0]
        #expect(r.state == .complete && r.detail.hasSuffix("Download finished by 10:00."))
    }

    @Test func leftoverDuplicateEpisodeIsHeldForReview() throws {
        let tree = try Fixture.Tree(fixture: "tree.json")
        let o = try tree.organizer()
        o.scan()
        o.scan()
        let held = o.store.queue().first { $0.sourcePaths.contains { $0.hasSuffix("The.Bear.S02E04.1080p.mkv") } }
        #expect(held?.blockedReason?.contains("already exist") == true)
        #expect(tree.exists("sources/quark/The.Bear.S02E04.1080p.mkv"))
    }

    @Test func unavailableSourceKeepsQueueAndIsNotReportedEmpty() throws {
        let tree = try Fixture.Tree(sources: ["baidu-manual": ["Unknown Title/clip.mkv"]], library: [:])
        let o = try tree.organizer()
        o.scan()
        #expect(o.store.queue().count == 1)
        // Simulate the volume going away.
        try FileManager.default.moveItem(at: tree.url("sources/baidu-manual"), to: tree.url("offline"))
        let summary = o.scan()
        #expect(o.store.queue().count == 1, "queue survives an unavailable source")
        #expect(summary.sources.first { $0.source.id == "baidu-manual" }?.state == .unavailable)
        #expect(o.store.reports().first?.state == .needsAttention)
    }

    @Test func movieCollisionNeverOverwrites() throws {
        let tree = try Fixture.Tree(sources: ["quark": ["A (2020)/A.2020.mkv", "A (2020)/A.2020.srt"]],
                                    library: ["foreign-movies": ["Other/keep.txt"]])
        // Pre-existing file inside the would-be target folder name.
        try Fixture.Tree.touch(tree.url("library/foreign-movies/A (2020)/A (2020).mkv"), bytes: 3)
        #expect(throws: PlanError.self) {
            try MovePlanner.moviePlan(source: tree.url("sources/quark/A (2020)"), destinationRoot: tree.url("library/foreign-movies"), name: "A (2020)")
        }
        #expect(tree.exists("sources/quark/A (2020)/A.2020.mkv"))
    }

    @Test func manualResolveAndDismiss() throws {
        let tree = try Fixture.Tree(sources: ["quark": ["黑色骑手 (2008)/黑色骑手 (2008).mkv", "Junk/clip.mkv"]], library: [:])
        let o = try tree.organizer()
        o.scan()
        let queue = o.store.queue()
        let knight = try #require(queue.first { $0.name == "黑色骑手 (2008)" })
        try o.resolve(itemID: knight.id, name: "The Dark Knight (2008)", destinationID: "foreign-movies")
        #expect(tree.exists("library/foreign-movies/The Dark Knight (2008)/The Dark Knight (2008).mkv"))
        let junk = try #require(o.store.queue().first { $0.name == "Junk" })
        try o.dismiss(itemID: junk.id)
        o.scan()
        #expect(o.store.queue().isEmpty, "dismissed items do not come back")
        #expect(tree.exists("sources/quark/Junk/clip.mkv"), "dismiss leaves files untouched")
    }

    @Test func manualTVResolveMergesOnlyMissingEpisodes() throws {
        let tree = try Fixture.Tree(sources: ["quark": ["Severance/Season 1/Severance.S01E01.mkv", "Severance/Season 1/Severance.S01E02.mkv"]],
                                    library: ["foreign-tv": ["Severance (2022)/Season 01/Severance (2022) S01E01.mkv"]])
        let o = try tree.organizer()
        o.scan()
        // The library match already lifts this to a clean case and merges automatically.
        #expect(tree.files(under: "library/foreign-tv/Severance (2022)") ==
                ["Season 01/Severance (2022) S01E01.mkv", "Season 01/Severance (2022) S01E02.mkv"])
        #expect(tree.exists("sources/quark/Severance/Season 1/Severance.S01E01.mkv"))
    }

    @Test func emptiedSeasonFolderIsRemovedButRootIsKept() throws {
        let tree = try Fixture.Tree(sources: ["quark": ["Season 2/Shogun.S02E01.mkv", "Season 2/Shogun.S02E02.mkv"]], library: [:])
        let o = try tree.organizer()
        o.scan()
        let item = try #require(o.store.queue().first)
        try o.resolve(itemID: item.id, name: "Shogun", destinationID: "foreign-tv")
        #expect(tree.files(under: "library/foreign-tv/Shogun") == ["Season 02/Shogun S02E01.mkv", "Season 02/Shogun S02E02.mkv"])
        #expect(!tree.exists("sources/quark/Season 2"))
        #expect(tree.exists("sources/quark"))
    }

    @Test func ambiguousSeriesAcrossCategoriesIsNotAutomatic() throws {
        let tree = try Fixture.Tree(sources: ["quark": ["Bluey.S01E03.mkv"]],
                                    library: ["kids-tv": ["Bluey/Season 01/Bluey S01E01.mkv"], "foreign-tv": ["Bluey (2018)/Season 01/Bluey S01E02.mkv"]])
        let o = try tree.organizer()
        o.scan()
        #expect(tree.exists("sources/quark/Bluey.S01E03.mkv"))
        #expect(o.store.queue().first?.guesses.first?.reason.contains("more than one category") == true)
    }

    @Test func interruptedMoveIsReported() throws {
        let tree = try Fixture.Tree(sources: [:], library: [:])
        let o = try tree.organizer()
        let plan = MovePlan(title: "X", steps: [MoveStep(source: tree.url("a"), target: tree.url("b"))], cleanupDirectories: [])
        try o.store.begin(plan)
        o.reportInterruptedMoves()
        #expect(o.store.reports().first?.type == "Interrupted move needs inspection")
        #expect(o.store.interruptedPlans().isEmpty)
    }

    @Test func scheduleSlots() throws {
        var s = ScheduleConfig()
        s.timeZone = "Asia/Tokyo"
        let tzAllDay = TimeZone(identifier: "Asia/Tokyo")!
        var calAllDay = Calendar(identifier: .gregorian); calAllDay.timeZone = tzAllDay
        let allDay = { (h: Int, m: Int) in calAllDay.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: h, minute: m))! }
        // Default: every 30 minutes around the clock.
        #expect(Schedule.next(after: allDay(3, 10), config: s) == allDay(3, 30))
        #expect(Schedule.next(after: allDay(23, 30), config: s) == calAllDay.date(byAdding: .day, value: 1, to: allDay(0, 0)))
        // A daytime window still works when configured.
        s.firstMinuteOfDay = 9 * 60 + 30
        s.lastMinuteOfDay = 22 * 60
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let at = { (h: Int, m: Int) in cal.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: h, minute: m))! }
        #expect(Schedule.next(after: at(8, 0), config: s) == at(9, 30))
        #expect(Schedule.next(after: at(9, 30), config: s) == at(10, 0))
        #expect(Schedule.next(after: at(22, 0), config: s) == cal.date(byAdding: .day, value: 1, to: at(9, 30)))
    }
}
