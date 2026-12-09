import Foundation
import Testing
@testable import OrganizerCore
@testable import QuarkAdapter

@Suite struct QuarkPlannerTests {
    @Test func nameCleaning() {
        #expect(QuarkNames.clean("繁花 更新") == "繁花")
        #expect(QuarkNames.clean("Movie.2020.mkv.qkdownloading") == "Movie.2020.mkv")
        #expect(QuarkNames.clean("clip-0123456789ab.mp4") == "clip.mp4")
        #expect(QuarkNames.key("The Bear (2022)") == QuarkNames.key("The.Bear.(2022)"))
        #expect(QuarkNames.key("Movie.2020.mkv") == QuarkNames.key("Movie.2020.mkv.qkdownloading"))
    }

    @Test func decisions() async throws {
        let tree = try Fixture.Tree(sources: ["quark": ["Downloading Show/a.mkv.qkdownloading", "Finished (2020)/Finished (2020).mkv"]],
                                    library: ["foreign-movies": ["Inception (2010)/Inception (2010).mkv"],
                                              "chinese-tv": ["繁花/Season 01/繁花 S01E01.mkv"]])
        let rows = [
            QuarkRow(rawName: "Brand New (2024)", kind: "文件夹"),
            QuarkRow(rawName: "Downloading Show", kind: "文件夹"),
            QuarkRow(rawName: "Finished (2020)", kind: "文件夹"),
            QuarkRow(rawName: "Inception.2010.1080p", kind: "文件夹"),
            QuarkRow(rawName: "繁花 更新", kind: "文件夹"),
            QuarkRow(rawName: "readme.txt", kind: "文档"),
            QuarkRow(rawName: "Loose.Clip.2023.mp4", kind: ""),
            QuarkRow(rawName: "Old Download", kind: "文件夹"),
        ]
        let seen = [QuarkNames.key("Old Download"): "started"]
        let d = await QuarkPlanner(config: tree.config).decide(rows: rows, seen: seen)
        func verdict(_ name: String) -> QuarkDecision.Verdict? { d.first { $0.row.name == name }?.verdict }
        #expect(verdict("Brand New (2024)") == .download)
        #expect(verdict("Downloading Show") == .alreadyLocal)
        #expect(verdict("Finished (2020)") == .alreadyLocal)
        #expect(verdict("Inception.2010.1080p") == .inLibrary)
        #expect(verdict("繁花") == .needsAttention, "update badge on an organized series is surfaced, not re-downloaded")
        #expect(verdict("readme.txt") == .notMedia)
        #expect(verdict("Loose.Clip.2023.mp4") == .download)
        #expect(verdict("Old Download") == .recheck, "remembered folder with no recorded contents is looked inside once")
    }
}

@Suite struct QuarkMemoryTests {
    let now = ISO8601DateFormatter().date(from: "2026-11-13T10:00:00+08:00")!

    @Test func timesAreNormalized() {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.dateComponents([.year, .month, .day], from: now)
        let d = String(format: "%04d-%02d-%02d", today.year!, today.month!, today.day!)
        #expect(QuarkRow(rawName: "a", kind: "文件夹", modified: "今天 9:05").normalizedTime(now: now) == "\(d) 09:05")
        #expect(QuarkRow(rawName: "a", kind: "文件夹", modified: "2026/10/27 16:46").normalizedTime(now: now) == "2026-10-27 16:46")
        #expect(QuarkRow(rawName: "a", kind: "文件夹", modified: "5分钟前").normalizedTime(now: now) == nil)
        // Yesterday's "今天" equals today's "昨天".
        let yesterday = cal.date(byAdding: .day, value: 1, to: now)!
        #expect(QuarkRow(rawName: "a", kind: "", modified: "今天 12:32").normalizedTime(now: now)
                == QuarkRow(rawName: "a", kind: "", modified: "昨天 12:32").normalizedTime(now: yesterday))
    }

    @Test func rememberedFolderIsRecheckedOnlyWhenQuarkShowsAChange() async throws {
        let tree = try Fixture.Tree(sources: [:], library: [:])
        let p = QuarkPlanner(config: tree.config)
        let row = QuarkRow(rawName: "嫁金钗", kind: "文件夹", modified: "2026/11/10 20:00")
        let same = QuarkMemory(name: "嫁金钗", status: "started", contents: ["01"], shareTime: "2026-11-10 20:00")
        #expect(await p.decide(rows: [row], memory: [QuarkNames.key("嫁金钗"): same], now: now)[0].verdict == .startedBefore)

        var older = same; older.shareTime = "2026-11-01 08:00"
        #expect(await p.decide(rows: [row], memory: [QuarkNames.key("嫁金钗"): older], now: now)[0].verdict == .recheck)

        let badge = QuarkRow(rawName: "嫁金钗 更新", kind: "文件夹", modified: "2026/11/10 20:00")
        #expect(await p.decide(rows: [badge], memory: [QuarkNames.key("嫁金钗"): same], now: now)[0].verdict == .recheck)

        var unknown = same; unknown.contents = nil
        #expect(await p.decide(rows: [row], memory: [QuarkNames.key("嫁金钗"): unknown], now: now)[0].verdict == .recheck)

        // A remembered loose file is simply skipped.
        let file = QuarkRow(rawName: "Movie.2020.mkv", kind: "视频")
        #expect(await p.decide(rows: [file], memory: [QuarkNames.key("Movie.2020.mkv"): QuarkMemory(name: "Movie.2020.mkv", status: "started")], now: now)[0].verdict == .startedBefore)
    }

    @Test func sameFolderNameWithNewEpisodesDownloadsAgain() {
        let row = QuarkRow(rawName: "嫁金钗", kind: "文件夹")
        let eps1to10 = (1...10).map { QuarkRow(rawName: String(format: "嫁金钗 第%02d集.mp4", $0), kind: "视频") }
        let eps1to30 = (1...30).map { QuarkRow(rawName: String(format: "嫁金钗 第%02d集.mp4", $0), kind: "视频") }
        let mem = QuarkMemory(name: "嫁金钗", status: "started", contents: eps1to10.map { $0.contentKey(now: now) })

        let (later, keys) = QuarkPlanner.recheck(row, memory: mem, current: eps1to30 + [QuarkRow(rawName: "说明.txt", kind: "文档")], now: now)
        #expect(later.verdict == .download)
        #expect(later.why.contains("20 new item(s)"))
        #expect(keys.count == 30, "remembers the new contents, ignoring non-media")

        let (same, _) = QuarkPlanner.recheck(row, memory: mem, current: eps1to10, now: now)
        #expect(same.verdict == .startedBefore)

        // Nothing recorded yet (downloaded by an older version): record a baseline, do not download.
        var unknown = mem; unknown.contents = nil
        let (baseline, baseKeys) = QuarkPlanner.recheck(row, memory: unknown, current: eps1to30, now: now)
        #expect(baseline.verdict == .startedBefore && baseKeys.count == 30)
    }

    @Test func seasonSubfolderWithNewTimeCountsAsNew() {
        let row = QuarkRow(rawName: "Show", kind: "文件夹")
        let s1 = QuarkRow(rawName: "Season 1", kind: "文件夹", modified: "2026/10/01 10:00")
        let mem = QuarkMemory(name: "Show", status: "started", contents: [s1.contentKey(now: now)])
        let s1Updated = QuarkRow(rawName: "Season 1", kind: "文件夹", modified: "2026/11/12 10:00")
        #expect(QuarkPlanner.recheck(row, memory: mem, current: [s1Updated], now: now).0.verdict == .download)
        #expect(QuarkPlanner.recheck(row, memory: mem, current: [s1], now: now).0.verdict == .startedBefore)
    }

    @Test func memoryIsStoredAndUpgradedFromOldEntries() throws {
        let tree = try Fixture.Tree(sources: [:], library: [:])
        let o = try tree.organizer()
        try o.store.recordQuarkSeen(name: "Old", status: "started")
        #expect(o.store.quarkMemory()[QuarkNames.key("Old")]?.contents == nil)
        try o.store.rememberQuark(name: "嫁金钗", status: "started", contents: ["b", "a"], shareTime: "2026-11-10 20:00")
        let m = try #require(o.store.quarkMemory()[QuarkNames.key("嫁金钗")])
        #expect(m.contents == ["a", "b"] && m.shareTime == "2026-11-10 20:00" && m.status == "started")
        try o.store.recordQuarkSeen(name: "嫁金钗", status: "approved")
        #expect(o.store.quarkMemory()[QuarkNames.key("嫁金钗")]?.contents == ["a", "b"], "status changes keep the contents")
    }
}
