import Foundation

/// Filesystem helpers mirroring the legacy scanner's rules.
/// Hidden directories are never descended into; hidden files are not media.
public enum MediaFS {
    public static let mediaExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "wmv", "mpeg", "mpg", "ts", "m2ts", "webm", "iso"]
    public static let downloadMarkers = [".qkdownloading", ".baiduyun.p.downloading", ".downloading"]

    static var fm: FileManager { FileManager.default }

    public static func hasMediaExtension(_ name: String) -> Bool {
        !name.hasPrefix(".") && mediaExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    public static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public static func isFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    public static func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    public static func isMediaFile(_ url: URL) -> Bool { hasMediaExtension(url.lastPathComponent) && isFile(url) }

    public static func isDownloadMarker(_ name: String) -> Bool {
        let lowered = name.casefolded
        return downloadMarkers.contains { lowered.hasSuffix($0) }
    }

    /// Sorted children (by casefolded name). Throws when the directory is unreadable.
    public static func children(_ url: URL) throws -> [URL] {
        let names = try fm.contentsOfDirectory(atPath: url.path)
        return names.sorted { $0.casefolded < $1.casefolded }.map { url.appendingPathComponent($0) }
    }

    public struct WalkEntry {
        public let directory: URL
        public let files: [String]
    }

    /// Directory entries with their type, fetched in bulk (one call per folder, not one stat per file).
    /// This matters on a large spinning-disk RAID.
    static func listing(_ dir: URL) throws -> [(name: String, isDir: Bool, isLink: Bool)] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])
        return urls.map { u in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return (u.lastPathComponent, v?.isDirectory ?? false, v?.isSymbolicLink ?? false)
        }
    }

    /// Names of non-hidden subfolders of `dir` (empty when unreadable).
    public static func childDirectories(_ dir: URL) -> [String] {
        ((try? listing(dir)) ?? []).filter { $0.isDir && !$0.isLink && !$0.name.hasPrefix(".") }.map(\.name)
            .sorted { $0.casefolded < $1.casefolded }
    }

    /// `os.walk` equivalent: top-down, skips hidden subdirectories, records errors instead of hiding them.
    public static func walk(_ root: URL, errors: inout [String]) -> [WalkEntry] {
        var result: [WalkEntry] = []
        var stack = [root]
        while let dir = stack.popLast() {
            let entries: [(name: String, isDir: Bool, isLink: Bool)]
            do { entries = try listing(dir) } catch {
                errors.append("\(dir.path): \(error.localizedDescription)")
                continue
            }
            var files: [String] = []
            var subdirs: [URL] = []
            for e in entries {
                if e.isLink && !e.isDir {
                    // A symlink: listed as a file, never followed (os.walk default).
                    files.append(e.name)
                } else if e.isDir {
                    if !e.name.hasPrefix(".") { subdirs.append(dir.appendingPathComponent(e.name)) }
                } else {
                    files.append(e.name)
                }
            }
            result.append(WalkEntry(directory: dir, files: files))
            stack.append(contentsOf: subdirs.sorted { $0.lastPathComponent.casefolded > $1.lastPathComponent.casefolded })
        }
        return result
    }

    public static func walk(_ root: URL) -> [WalkEntry] {
        var errors: [String] = []
        return walk(root, errors: &errors)
    }

    public static func containsDownloadMarker(_ url: URL) -> Bool {
        if isFile(url) { return isDownloadMarker(url.lastPathComponent) }
        return walk(url).contains { $0.files.contains(where: isDownloadMarker) }
    }

    public static func directoryHasMedia(_ url: URL) -> Bool {
        walk(url).contains { $0.files.contains(where: hasMediaExtension) }
    }

    public static func mediaFilesBelow(_ url: URL) -> [URL] {
        if isFile(url) { return isMediaFile(url) ? [url] : [] }
        var results: [URL] = []
        for entry in walk(url) {
            for name in entry.files where hasMediaExtension(name) {
                results.append(entry.directory.appendingPathComponent(name))
            }
        }
        return results.sorted { $0.path.casefolded < $1.path.casefolded }
    }

    public struct TreeInspection {
        public var media: [URL]
        public var hasMarkers: Bool
        public var readable: Bool
    }

    /// Media files, marker state, and whether the tree was fully readable.
    /// A missing path is "readable and empty"; an unreadable one is never reported as empty.
    public static func inspectTree(_ url: URL) -> TreeInspection {
        guard exists(url) else { return TreeInspection(media: [], hasMarkers: false, readable: true) }
        if !isDirectory(url) {
            return TreeInspection(media: isMediaFile(url) ? [url] : [], hasMarkers: isDownloadMarker(url.lastPathComponent), readable: true)
        }
        var errors: [String] = []
        var media: [URL] = []
        var markers = false
        for entry in walk(url, errors: &errors) {
            for name in entry.files {
                if isDownloadMarker(name) { markers = true }
                else if hasMediaExtension(name) { media.append(entry.directory.appendingPathComponent(name)) }
            }
        }
        return TreeInspection(media: media.sorted { $0.path.casefolded < $1.path.casefolded }, hasMarkers: markers, readable: errors.isEmpty)
    }

    /// Media file count for a library root; nil + error when any part is unreadable (never a false zero).
    public static func mediaCount(_ url: URL) -> (Int?, String?) {
        var errors: [String] = []
        let entries = walk(url, errors: &errors)
        if !errors.isEmpty { return (nil, errors.prefix(3).joined(separator: "; ")) }
        return (entries.reduce(0) { $0 + $1.files.filter(hasMediaExtension).count }, nil)
    }

    public struct Stat { public var size: Int64; public var mtime: Date; public var mtimeNs: Int64 }

    public static func stat(_ url: URL) -> Stat? {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let date = (attrs[.modificationDate] as? Date) ?? .distantPast
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return Stat(size: size, mtime: date, mtimeNs: Int64(date.timeIntervalSince1970 * 1_000_000_000))
    }

    /// Latest modification or status-change time of `url` and everything below it.
    /// Status-change time catches files Quark finishes by renaming (which keeps the cloud mtime).
    public static func newestChange(_ url: URL) -> Date? {
        func changed(_ path: String) -> Date? {
            var st = Darwin.stat()
            guard lstat(path, &st) == 0 else { return nil }
            let m = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
            let c = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9
            return Date(timeIntervalSince1970: max(m, c))
        }
        guard var newest = changed(url.path) else { return nil }
        guard isDirectory(url) else { return newest }
        for entry in walk(url) {
            if let d = changed(entry.directory.path), d > newest { newest = d }
            for name in entry.files {
                if let d = changed(entry.directory.appendingPathComponent(name).path), d > newest { newest = d }
            }
        }
        return newest
    }

    /// Path relative to `base`, or nil if `url` is not inside it.
    public static func relative(_ url: URL, to base: URL) -> [String]? {
        let a = url.standardizedFileURL.pathComponents, b = base.standardizedFileURL.pathComponents
        guard a.count >= b.count, Array(a.prefix(b.count)) == b else { return nil }
        return Array(a.dropFirst(b.count))
    }

    public static func isInside(_ url: URL, _ base: URL) -> Bool { relative(url, to: base) != nil }
}
