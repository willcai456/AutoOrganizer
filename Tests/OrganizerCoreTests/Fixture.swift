import Foundation
@testable import OrganizerCore

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!
        return try Data(contentsOf: url)
    }

    static func json(_ name: String) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data(name)) as! [String: Any]
    }

    /// A temporary media server layout: sources/<id>/… and library/<dest-id>/…
    final class Tree {
        let root: URL
        var config: AppConfig

        init(sources: [String: [String]], library: [String: [String]]) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("aotest-\(UUID().uuidString)").resolvingSymlinksInPath()
            let base = AppConfig.starter
            var srcs: [SourceFolder] = []
            for id in ["quark", "baidu-manual", "baidu-sync"] {
                let dir = root.appendingPathComponent("sources/\(id)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for rel in sources[id] ?? [] { try Tree.touch(dir.appendingPathComponent(rel)) }
                srcs.append(SourceFolder(id: id, name: id, path: dir.path, skipWhileSyncing: id == "baidu-sync"))
            }
            var dests: [Destination] = []
            for d in base.destinations {
                let dir = root.appendingPathComponent("library/\(d.id)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for rel in library[d.id] ?? [] { try Tree.touch(dir.appendingPathComponent(rel)) }
                var copy = d; copy.path = dir.path; dests.append(copy)
            }
            config = AppConfig(sources: srcs, destinations: dests)
            config.downloadSettleMinutes = 0 // fixture files are brand new
        }

        convenience init(fixture: String) throws {
            let j = try Fixture.json(fixture)
            try self.init(sources: j["sources"] as! [String: [String]], library: j["library"] as! [String: [String]])
        }

        static func touch(_ url: URL, bytes: Int = 0) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x41, count: bytes).write(to: url)
        }

        func url(_ rel: String) -> URL { root.appendingPathComponent(rel) }
        func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: url(rel).path) }
        func rel(_ path: String) -> String { path.replacingOccurrences(of: root.path + "/", with: "") }

        func files(under rel: String) -> [String] {
            let base = url(rel)
            let e = FileManager.default.enumerator(atPath: base.path)
            var out: [String] = []
            while let p = e?.nextObject() as? String {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: base.appendingPathComponent(p).path, isDirectory: &isDir)
                if !isDir.boolValue { out.append(p) }
            }
            return out.sorted()
        }

        func organizer() throws -> Organizer {
            let store = try Store(url: root.appendingPathComponent("db/test.sqlite"))
            let o = Organizer(store: store, config: config)
            o.audioLanguages = { _ in [] }
            return o
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }
}
