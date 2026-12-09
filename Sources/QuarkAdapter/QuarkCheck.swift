import Foundation
import OrganizerCore

public struct QuarkCheckResult: Sendable {
    public var state: ReportState
    public var detail: String
    public var decisions: [QuarkDecision] = []
    public var started: [String] = []
    public var auditFolder: URL?
}

/// The single Quark workflow used by both the schedule and the dashboard button:
/// Home → 来自：分享 → refresh → read → compare → download → verify.
///
/// It does not run a full local scan first: the comparison reads the download folders' top-level
/// entries and a name-only library index directly, which is all it needs and takes seconds.
public final class QuarkCheck: @unchecked Sendable {
    let organizer: Organizer
    let supportFolder: URL
    let log: @Sendable (String) -> Void

    public init(organizer: Organizer, supportFolder: URL, log: @escaping @Sendable (String) -> Void) {
        self.organizer = organizer; self.supportFolder = supportFolder; self.log = log
    }

    var config: AppConfig { organizer.config }

    public func run() async -> QuarkCheckResult {
        guard !config.needsSetup else {
            return QuarkCheckResult(state: .needsAttention, detail: "Choose your folders in Settings first. Nothing was checked.")
        }

        let qc = config.quark
        let driver = QuarkDriver(config: qc, auditFolder: supportFolder.appendingPathComponent("quark-audit"), log: log)
        var result: QuarkCheckResult
        do {
            _ = try await driver.acquire()
            try await driver.openShareFolder()
            try await driver.refresh()
            let rows = try await driver.readListing()
            log("Comparing \(rows.count) row(s) with the download folders and libraries")
            var embyNote = ""
            var embyIndex: EmbyIndex?
            var lookup: EmbyLookup?
            if !config.embyAPIKey.isEmpty {
                let client = EmbyClient(baseURL: config.embyURL, apiKey: config.embyAPIKey)
                do {
                    let items = try await client.libraryItems()
                    embyIndex = EmbyIndex(items: items); lookup = client
                    log("Emby library: \(items.filter { $0.type == "Movie" }.count) movie(s), \(items.filter { $0.type == "Series" }.count) series")
                } catch {
                    embyNote = " Emby lookup unavailable (\(error.localizedDescription)); compared by folder names only."
                    log("Emby lookup unavailable: \(error.localizedDescription)")
                }
            }
            let memory = organizer.store.quarkMemory()
            var decisions = await QuarkPlanner(config: config).decide(rows: rows, memory: memory,
                                                                      emby: embyIndex, lookup: lookup, log: log)
            // Folders downloaded before: look inside when Quark shows a change, so new episodes
            // added under the same folder name are downloaded.
            var contents: [String: [String]] = [:]
            for i in decisions.indices where decisions[i].verdict == .recheck {
                let row = decisions[i].row
                guard let mem = memory[QuarkNames.key(row.name)] else { continue }
                do {
                    let inside = try await driver.readSubfolder(row.name)
                    let (d, keys) = QuarkPlanner.recheck(row, memory: mem, current: inside)
                    decisions[i] = d
                    contents[row.name] = keys
                    log("\(row.name): \(d.why)")
                    if d.verdict == .startedBefore {
                        try? organizer.store.rememberQuark(name: row.name, status: "started", contents: keys, shareTime: row.normalizedTime())
                    }
                } catch {
                    decisions[i] = QuarkDecision(row: row, verdict: .needsAttention,
                                                 why: "Downloaded before; could not look inside to check for new files (\(error.localizedDescription)).")
                }
            }
            // New folders: note what is inside before downloading, so later additions can be told apart.
            if !qc.dryRun {
                for d in decisions where d.verdict == .download && d.row.isFolder && contents[d.row.name] == nil {
                    if let inside = try? await driver.readSubfolder(d.row.name) { contents[d.row.name] = inside.filter(\.isMedia).map { $0.contentKey() } }
                }
            }
            QuarkCheck.saveDecisions(decisions, store: organizer.store)
            let toDownload = decisions.filter { $0.verdict == .download }.map(\.row.name)
            let attention = decisions.filter { $0.verdict == .needsAttention }
            let summary = "Read \(rows.count) row(s) in \(qc.shareFolderName): \(toDownload.count) new, \(decisions.filter { $0.verdict == .alreadyLocal || $0.verdict == .startedBefore }.count) already downloaded, \(decisions.filter { $0.verdict == .inLibrary }.count) already organized."
            let attentionNote = (attention.isEmpty ? "" : " Needs attention: " + attention.map { "\($0.row.name) — \($0.why)" }.joined(separator: "; ")) + embyNote

            if toDownload.isEmpty {
                result = QuarkCheckResult(state: attention.isEmpty && embyNote.isEmpty ? .complete : .needsAttention,
                                          detail: "\(summary) No new eligible media.\(attentionNote)", decisions: decisions)
            } else if qc.dryRun {
                result = QuarkCheckResult(state: .needsAttention,
                                          detail: "\(summary) Dry run — would download: \(toDownload.joined(separator: ", ")). Turn off dry run in Settings to start downloads.\(attentionNote)",
                                          decisions: decisions)
            } else {
                let selected = try await driver.download(toDownload)
                let verified = await verify(selected, driver: driver)
                for name in verified {
                    let row = rows.first { $0.name == name }
                    try? organizer.store.rememberQuark(name: name, status: "started", contents: contents[name], shareTime: row?.normalizedTime())
                }
                let unverified = selected.filter { !verified.contains($0) }
                let state: ReportState = unverified.isEmpty && selected.count == toDownload.count && attention.isEmpty && embyNote.isEmpty ? .downloading : .needsAttention
                var detail = "\(summary) Started and verified: \(verified.isEmpty ? "none" : verified.joined(separator: ", "))."
                if !unverified.isEmpty { detail += " Pressed Download but could not verify a transfer for: \(unverified.joined(separator: ", "))." }
                let notSelected = Set(toDownload).subtracting(selected)
                if !notSelected.isEmpty { detail += " Could not select: \(notSelected.sorted().joined(separator: ", "))." }
                result = QuarkCheckResult(state: state, detail: detail + attentionNote, decisions: decisions, started: verified)
            }
        } catch {
            result = QuarkCheckResult(state: .error, detail: "Quark check failed: \(error.localizedDescription)")
        }
        result.auditFolder = driver.audit?.path
        if let folder = result.auditFolder, FileManager.default.fileExists(atPath: folder.path) { result.detail += " Screenshots: \(folder.path)" }
        try? organizer.store.addReport(Report(type: "Quark share check", detail: result.detail, state: result.state))
        return result
    }

    /// The last check's per-row decisions, kept so the dashboards can offer Download anyway / Don't download.
    public static func saveDecisions(_ d: [QuarkDecision], store: Store) {
        if let data = try? JSONEncoder().encode(d), let text = String(data: data, encoding: .utf8) { try? store.setMeta("last_quark_decisions", text) }
    }

    public static func lastDecisions(store: Store) -> [QuarkDecision] {
        guard let text = store.meta("last_quark_decisions"), let d = try? JSONDecoder().decode([QuarkDecision].self, from: Data(text.utf8)) else { return [] }
        return d
    }

    /// A start counts only when the download folder gains the item (in progress or finished) or Transfers lists it.
    func verify(_ names: [String], driver: QuarkDriver) async -> [String] {
        guard let source = config.source(id: config.quark.downloadSourceID) else { return [] }
        var verified = Set<String>()
        for _ in 0..<30 where verified.count < names.count {
            let keys = Set(((try? MediaFS.children(source.url)) ?? []).map { QuarkNames.key($0.lastPathComponent) })
            for n in names where keys.contains(QuarkNames.key(n)) { verified.insert(n) }
            if verified.count == names.count { break }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        let missing = names.filter { !verified.contains($0) }
        if !missing.isEmpty, let listed = try? await driver.transfersMention(missing) { verified.formUnion(listed) }
        return names.filter(verified.contains)
    }

    /// Write Quark's Accessibility map to a file for tuning on a new Quark version.
    public func exportAccessibilityMap() async throws -> URL {
        let driver = QuarkDriver(config: config.quark, auditFolder: nil, log: log)
        let text = try await driver.dumpTree()
        let url = supportFolder.appendingPathComponent("quark-accessibility-map.txt")
        try FileManager.default.createDirectory(at: supportFolder, withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
