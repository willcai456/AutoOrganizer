import Foundation
import OrganizerCore

/// Everything the web page renders, in one JSON document.
public struct DashboardSnapshot: Codable, Sendable {
    public struct Emby: Codable, Sendable {
        public var connected: Bool; public var server: String; public var version: String; public var detail: String
        public init(connected: Bool, server: String, version: String, detail: String) {
            self.connected = connected; self.server = server; self.version = version; self.detail = detail
        }
    }
    public struct Quark: Codable, Sendable {
        public var dryRun: Bool
        public var state: String?
        public var detail: String?
        public var log: [String]
        public var transfers: [Transfer]
        /// Rows of the last check a person can override (Needs attention / Already in library / ignored).
        public var choices: [Choice]
        public init(dryRun: Bool, state: String?, detail: String?, log: [String], transfers: [Transfer], choices: [Choice] = []) {
            self.dryRun = dryRun; self.state = state; self.detail = detail; self.log = log; self.transfers = transfers; self.choices = choices
        }
    }
    public struct Choice: Codable, Sendable {
        public var name: String; public var verdict: String; public var why: String
        public init(name: String, verdict: String, why: String) { self.name = name; self.verdict = verdict; self.why = why }
    }
    public struct Transfer: Codable, Sendable {
        public var filename: String; public var receivedBytes: Int64
        public init(filename: String, receivedBytes: Int64) { self.filename = filename; self.receivedBytes = receivedBytes }
    }
    public struct Source: Codable, Sendable {
        public var name: String; public var path: String; public var available: Bool; public var status: String
        public init(name: String, path: String, available: Bool, status: String) {
            self.name = name; self.path = path; self.available = available; self.status = status
        }
    }
    public struct Library: Codable, Sendable {
        public var id: String; public var name: String; public var kind: String; public var path: String
        public var count: Int?; public var error: String?
        public init(id: String, name: String, kind: String, path: String, count: Int?, error: String?) {
            self.id = id; self.name = name; self.kind = kind; self.path = path; self.count = count; self.error = error
        }
    }

    public var appName: String = "Auto Organizer"
    public var busy: String?
    public var lastScan: Date?
    public var nextRun: Date?
    public var threshold: Int
    public var emby: Emby?
    public var quark: Quark
    public var sources: [Source]
    public var libraries: [Library]
    public var queue: [QueueItem]
    public var reports: [Report]

    public init(busy: String?, lastScan: Date?, nextRun: Date?, threshold: Int, emby: Emby?, quark: Quark,
                sources: [Source], libraries: [Library], queue: [QueueItem], reports: [Report]) {
        self.busy = busy; self.lastScan = lastScan; self.nextRun = nextRun; self.threshold = threshold
        self.emby = emby; self.quark = quark; self.sources = sources; self.libraries = libraries
        self.queue = queue; self.reports = reports
    }
}
