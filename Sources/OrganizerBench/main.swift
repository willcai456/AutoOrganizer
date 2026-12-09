import Foundation
import OrganizerCore
import QuarkAdapter

// Dev benchmark: OrganizerBench <root>  — builds a large synthetic library under <root> (once) and times a scan.
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let fm = FileManager.default
func touch(_ u: URL) { try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); fm.createFile(atPath: u.path, contents: nil) }
if !fm.fileExists(atPath: root.appendingPathComponent("library").path) {
    for lib in ["chinese-movies", "foreign-movies", "kids-movies"] {
        for i in 0..<1500 { let n = "Movie \(lib) \(i) (\(1990 + i % 30))"; touch(root.appendingPathComponent("library/\(lib)/\(n)/\(n).mkv")); touch(root.appendingPathComponent("library/\(lib)/\(n)/\(n).srt")) }
    }
    for lib in ["chinese-tv", "foreign-tv", "kids-tv"] {
        for s in 0..<150 { for season in 1...3 { for e in 1...20 { touch(root.appendingPathComponent(String(format: "library/\(lib)/Show \(lib) \(s)/Season %02d/Show \(lib) \(s) S%02dE%02d.mkv", season, season, e))) } } }
    }
    for i in 0..<25 { touch(root.appendingPathComponent("sources/quark/新电影\(i) (2024)/新电影\(i).2024.1080p.mkv")) }
    for i in 0..<15 { touch(root.appendingPathComponent(String(format: "sources/baidu-manual/Unknown Show %d/S01E%02d.mkv", i, 1))) }
    try? fm.createDirectory(at: root.appendingPathComponent("sources/baidu-sync"), withIntermediateDirectories: true)
}
var c = AppConfig.starter
c.sources = ["quark", "baidu-manual", "baidu-sync"].map { SourceFolder(id: $0, name: $0, path: "") }
c.sources = c.sources.map { var s = $0; s.path = root.appendingPathComponent("sources/\(s.id)").path; return s }
c.destinations = c.destinations.map { var d = $0; d.path = root.appendingPathComponent("library/\(d.id)").path; return d }
let store = try Store(url: root.appendingPathComponent("db-\(UUID().uuidString).sqlite"))
let o = Organizer(store: store, config: c)
o.audioLanguages = { _ in [] }   // isolate filesystem/regex cost from ffprobe
func time(_ label: String, _ f: () -> Void) { let t = Date(); f(); print(label, String(format: "%.2fs", Date().timeIntervalSince(t))) }
time("TV library index") { _ = TVLibraryIndex.build(config: c) }
time("scan 1 (first)") { o.scan() }
time("scan 2 (repeat)") { o.scan() }
print("queue:", store.queue().count)
let rows = (0..<40).map { QuarkRow(rawName: "Share Item \($0) (2024)", kind: "文件夹") } + [QuarkRow(rawName: "Show chinese-tv 3", kind: "文件夹")]
let t0 = Date()
_ = await QuarkPlanner(config: c).decide(rows: rows, seen: [:])
print("Quark comparison (41 rows)", String(format: "%.2fs", Date().timeIntervalSince(t0)))
print("last report:", store.reports(limit: 1).first?.detail ?? "")
