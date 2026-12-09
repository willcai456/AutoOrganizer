import SwiftUI
import AppKit
import ServiceManagement
import OrganizerCore
import QuarkAdapter
import WebDashboard

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AppConfig
    @Published var queue: [QueueItem] = []
    @Published var reports: [Report] = []
    @Published var sourceStatus: [SourceStatus] = []
    @Published var counts: [String: (Int?, String?)] = [:]
    @Published var emby: StatusProbe.Emby?
    @Published var transfers: [StatusProbe.Transfer] = []
    @Published var lastScan: Date?
    @Published var nextRun: Date?
    @Published var busy: String?
    @Published var quarkLog: [String] = []
    @Published var lastQuark: QuarkCheckResult?
    /// The last Quark check's rows (persisted), for Download anyway / Don't download.
    @Published var quarkDecisions: [QuarkDecision] = []
    @Published var alert: String?
    @Published var startupError: String?
    @Published var webStatus: String = "Off"
    @Published var webAddresses: [String] = []

    let organizer: Organizer?
    let supportFolder: URL
    private var timers: [Task<Void, Never>] = []
    private var webServer: WebServer?

    // Quark download completion watch.
    /// True while Quark downloads that a check started (or that were seen in progress) have not finished yet.
    private var awaitingQuark = false
    /// When the last Quark check pressed Download; covers downloads that finish before a poll ever sees them.
    private var quarkStartedAt: Date?
    private var emptyPolls = 0
    /// A completion was detected while another job ran; scan as soon as it is free.
    private var scanAfterDownloads = false
    /// A Download anyway was chosen while another job ran; run the Quark check as soon as it is free.
    private var quarkAfterBusy = false

    init() {
        supportFolder = Store.defaultURL().deletingLastPathComponent()
        do {
            let store = try Store(url: Store.defaultURL())
            let config = store.loadConfig() ?? AppConfig.starter
            if store.loadConfig() == nil { try? store.saveConfig(config) }
            organizer = Organizer(store: store, config: config)
            self.config = config
        } catch {
            organizer = nil
            config = AppConfig.starter
            startupError = error.localizedDescription
        }
        organizer?.reportInterruptedMoves()
        if (organizer?.store.downloadingReportCount() ?? 0) > 0 { awaitingQuark = true }
        reload()
        startTimers()
        applyWebConfig()
        // Catch up on anything that finished downloading while the app was not running (local only, never Quark).
        if !config.needsSetup { scanNow() }
    }

    var store: Store? { organizer?.store }

    func reload() {
        guard let organizer else { return }
        queue = organizer.store.queue()
        reports = organizer.store.reports()
        lastScan = organizer.lastScan
        quarkDecisions = QuarkCheck.lastDecisions(store: organizer.store)
        nextRun = config.schedule.enabled ? Schedule.next(after: Date(), config: config.schedule) : nil
    }

    // MARK: Jobs (one at a time; the Quark check never races a local scan)

    private func runExclusive(_ label: String, _ job: @escaping @Sendable () async -> Void) async -> Bool {
        guard busy == nil else { return false }
        busy = label
        await job()
        busy = nil
        reload()
        refreshCounts()
        return true
    }

    static let setupMessage = "Choose your download and library folders in Settings first."
    static let busyMessage = "Another check is already running. Try again when it finishes."

    @discardableResult
    func scanNow() -> String? {
        guard let organizer else { return startupError ?? "The organizer is not available." }
        guard !config.needsSetup else { return Self.setupMessage }
        guard busy == nil else { return Self.busyMessage }
        Task { await runScan() }
        return nil
    }

    /// Local scan; waits until it finishes. Returns false if another job was running.
    @discardableResult
    func runScan() async -> Bool {
        guard let organizer else { return false }
            let summaryBox = SummaryBox()
            let started = await runExclusive("Checking local folders") {
                let s = await Task.detached {
                    organizer.scan { phase in Task { @MainActor in if self.busy != nil { self.busy = "Checking local folders — \(phase.lowercased())" } } }
                }.value
                await summaryBox.set(s)
            }
            if let s = await summaryBox.value { sourceStatus = s.sources }
            return started
    }

    @discardableResult
    func quarkNow() -> String? {
        guard let organizer else { return startupError ?? "The organizer is not available." }
        guard !config.needsSetup else { return Self.setupMessage }
        guard busy == nil else { return Self.busyMessage }
        Task { await runQuark() }
        return nil
    }

    /// Quark share check; waits until it finishes. Returns false if another job was running.
    @discardableResult
    func runQuark() async -> Bool {
        guard let organizer else { return false }
        quarkLog = []
        let check = QuarkCheck(organizer: organizer, supportFolder: supportFolder) { line in
            Task { @MainActor in self.quarkLog.append(line) }
        }
        let box = ResultBox()
        let started = await runExclusive("Checking Quark") { await box.set(await check.run()) }
        if started {
            lastQuark = await box.value
            if let r = lastQuark, !r.started.isEmpty { awaitingQuark = true; quarkStartedAt = Date(); emptyPolls = 0 }
        }
        return started
    }

    func exportQuarkMap() {
        guard let organizer else { return }
        Task {
            let check = QuarkCheck(organizer: organizer, supportFolder: supportFolder) { _ in }
            do {
                let url = try await check.exportAccessibilityMap()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { alert = error.localizedDescription }
        }
    }

    func resolve(_ item: QueueItem, name: String, destination: String) {
        Task { if let e = await performResolve(id: item.id, name: name, destination: destination) { alert = e } }
    }

    /// Shared by the window and the web dashboard. Returns an error message, or nil on success.
    func performResolve(id: String, name: String, destination: String) async -> String? {
        guard let organizer else { return "The organizer is not available." }
        let label = queue.first { $0.id == id }.map { "Organizing \($0.name)" } ?? "Organizing"
        let errorBox = ErrorBox()
        let started = await runExclusive(label) {
            do { _ = try await Task.detached { try organizer.resolve(itemID: id, name: name, destinationID: destination) }.value }
            catch { await errorBox.set(error.localizedDescription) }
        }
        if !started { return Self.busyMessage }
        return await errorBox.value
    }

    /// Rows a person may want to override: held as uncertain, matched to the library, or ignored.
    var quarkChoices: [QuarkDecision] {
        quarkDecisions.filter { [.needsAttention, .inLibrary, .ignored].contains($0.verdict) }
    }

    /// Download anyway → recorded as approved and a Quark check starts (now, or right after the current job).
    /// Don't download → never offered again.
    func performQuarkChoice(name: String, download: Bool) -> String? {
        guard let organizer else { return "The organizer is not available." }
        do { try organizer.store.recordQuarkSeen(name: name, status: download ? "approved" : "ignored") }
        catch { return error.localizedDescription }
        var d = quarkDecisions
        for i in d.indices where QuarkNames.key(d[i].row.name) == QuarkNames.key(name) {
            d[i].verdict = download ? .download : .ignored
            d[i].why = download ? "Approved: downloads at the next Quark check." : "Marked “don't download”."
        }
        QuarkCheck.saveDecisions(d, store: organizer.store)
        quarkDecisions = d
        try? organizer.store.addReport(Report(type: "Quark choice", detail: download ? "Download anyway: \(name)." : "Don't download: \(name).", state: .complete))
        reload()
        if download {
            if busy == nil { Task { await self.runQuark() } } else { quarkAfterBusy = true }
        }
        return nil
    }

    func dismiss(_ item: QueueItem) {
        if let e = performDismiss(id: item.id) { alert = e }
    }

    func performDismiss(id: String) -> String? {
        defer { reload() }
        do { try organizer?.dismiss(itemID: id); return nil } catch { return error.localizedDescription }
    }

    func save(_ newConfig: AppConfig) {
        let webChanged = newConfig.web != config.web
        do { try organizer?.updateConfig(newConfig); config = newConfig } catch { alert = error.localizedDescription }
        reload()
        refreshCounts()
        if webChanged { applyWebConfig() }
    }

    // MARK: Web dashboard

    func applyWebConfig() {
        webServer?.stop()
        webServer = nil
        webAddresses = []
        guard config.web.enabled, organizer != nil else { webStatus = "Off"; return }
        let server = WebServer(backend: self)
        do {
            try server.start(port: UInt16(clamping: config.web.port))
            webServer = server
            webStatus = "On — port \(server.port)"
            refreshWebAddresses(port: server.port)
        } catch {
            webStatus = "Could not start on port \(config.web.port): \(error.localizedDescription)"
        }
    }

    /// Addresses family devices can use: the .local name, LAN IPs, and the Tailscale IP (100.x).
    /// Computed off the main thread: Host lookups can block on DNS.
    func refreshWebAddresses(port: UInt16) {
        Task.detached {
            var hosts: [String] = []
            if let name = Host.current().localizedName { hosts.append(name.replacingOccurrences(of: " ", with: "-") + ".local") }
            hosts += Host.current().addresses.filter { !$0.contains(":") && !$0.hasPrefix("127.") && !$0.hasPrefix("169.254.") }.sorted()
            let urls = hosts.map { "http://\($0):\(port)" }
            await MainActor.run { self.webAddresses = urls }
        }
    }

    func makeSnapshot() -> DashboardSnapshot {
        let embyInfo = emby.map {
            DashboardSnapshot.Emby(connected: $0.connected, server: $0.server, version: $0.version,
                                   detail: $0.connected ? "\($0.server) \($0.version)" : ($0.error ?? config.embyURL))
        }
        let sources = config.sources.map { s -> DashboardSnapshot.Source in
            let status = sourceStatus.first { $0.source.id == s.id }
            let available = MediaFS.isDirectory(s.url)
            let text = status.map { $0.state == .scanned ? "\($0.discovered) new" : $0.state.rawValue } ?? (available ? "" : "Unavailable")
            return DashboardSnapshot.Source(name: s.name, path: s.path, available: available, status: text)
        }
        let libraries = config.destinations.map { d in
            DashboardSnapshot.Library(id: d.id, name: d.name, kind: d.kind.rawValue, path: d.path, count: counts[d.id]?.0, error: counts[d.id]?.1)
        }
        let quark = DashboardSnapshot.Quark(dryRun: config.quark.dryRun, state: lastQuark?.state.rawValue, detail: lastQuark?.detail,
                                            log: quarkLog, transfers: transfers.map { .init(filename: $0.filename, receivedBytes: $0.receivedBytes) },
                                            choices: quarkChoices.map { .init(name: $0.row.name, verdict: $0.verdict.label, why: $0.why) })
        return DashboardSnapshot(busy: busy, lastScan: lastScan, nextRun: nextRun, threshold: config.autoOrganizeThreshold,
                                 emby: embyInfo, quark: quark, sources: sources, libraries: libraries, queue: queue, reports: reports)
    }

    // MARK: Status refresh + schedule

    func refreshCounts() {
        let dests = config.destinations
        Task.detached {
            var result: [String: (Int?, String?)] = [:]
            for d in dests { result[d.id] = MediaFS.mediaCount(d.url) }
            let snapshot = result
            await MainActor.run { self.counts = snapshot }
        }
    }

    /// Called after each transfer poll. When Quark's transfers have all finished, mark the
    /// "Downloading" report done and run a local scan so the new files are guessed and organized
    /// right away instead of at the next scheduled slot.
    private func watchQuarkDownloads() {
        if !transfers.isEmpty {
            awaitingQuark = true; quarkStartedAt = nil; emptyPolls = 0
        } else if awaitingQuark {
            // A check that just pressed Download gets 90s for its first transfer file to appear.
            if let started = quarkStartedAt, Date().timeIntervalSince(started) < 90 { return }
            emptyPolls += 1
            // Two empty polls in a row (~20s): Quark is not just between two files.
            if emptyPolls >= 2 {
                awaitingQuark = false; quarkStartedAt = nil; emptyPolls = 0
                let time = Date().formatted(date: .omitted, time: .shortened)
                organizer?.store.finishDownloadingReports(note: "Download finished by \(time).")
                try? store?.addReport(Report(type: "Quark downloads finished",
                                             detail: "No Quark transfers left in progress. Checking local folders to guess and organize the new downloads.",
                                             state: .complete))
                reload()
                scanAfterDownloads = true
            }
        }
        if quarkAfterBusy, busy == nil {
            quarkAfterBusy = false
            Task { await self.runQuark() }
            return
        }
        if scanAfterDownloads, busy == nil {
            scanAfterDownloads = false
            Task { await self.runScan() }
        }
    }

    private func startTimers() {
        refreshCounts()
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.emby = await StatusProbe.emby(baseURL: self.config.embyURL)
                if let q = self.config.source(id: self.config.quark.downloadSourceID), !q.path.isEmpty {
                    let url = q.url
                    self.transfers = await Task.detached { StatusProbe.quarkTransfers(in: url) }.value
                    self.watchQuarkDownloads()
                }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        })
        timers.append(Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard self.config.schedule.enabled, let next = Schedule.next(after: Date(), config: self.config.schedule) else {
                    try? await Task.sleep(nanoseconds: 60_000_000_000); continue
                }
                self.nextRun = next
                // Sleep in short steps so config edits and wake-from-sleep are picked up.
                while Date() < next, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000_000) }
                if Date().timeIntervalSince(next) > 15 * 60 { continue } // woke long after the slot; wait for the next one
                if self.config.needsSetup { continue } // folders not chosen yet
                if self.busy != nil {
                    try? self.store?.addReport(Report(type: "Scheduled check skipped", detail: "Another check was still running at \(next.formatted(date: .omitted, time: .shortened)).", state: .needsAttention))
                    self.reload(); continue
                }
                // Each slot: Quark share check (starts new downloads), then the local scan (organizes finished ones).
                if self.config.schedule.includeQuark { await self.runQuark() }
                await self.runScan()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        })
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { alert = "Launch at login: \(error.localizedDescription)" }
            objectWillChange.send()
        }
    }
}

actor SummaryBox { var value: ScanSummary?; func set(_ v: ScanSummary) { value = v } }
actor ResultBox { var value: QuarkCheckResult?; func set(_ v: QuarkCheckResult) { value = v } }
actor ErrorBox { var value: String?; func set(_ v: String) { value = v } }

extension AppModel: DashboardBackend {
    nonisolated func snapshot() async -> DashboardSnapshot { await makeSnapshot() }
    nonisolated func startScan() async -> String? { await scanNow() }
    nonisolated func startQuark() async -> String? { await quarkNow() }
    nonisolated func resolve(id: String, name: String, destination: String) async -> String? {
        await performResolve(id: id, name: name, destination: destination)
    }
    nonisolated func dismiss(id: String) async -> String? { await performDismiss(id: id) }
    nonisolated func quarkChoice(name: String, download: Bool) async -> String? { await performQuarkChoice(name: name, download: download) }
}
