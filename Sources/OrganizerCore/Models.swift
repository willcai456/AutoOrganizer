import Foundation

public enum ReviewType: String, Codable, Sendable {
    case movie
    case tv
}

/// One recommendation for a queued item. Confidences are heuristic scores (0–100), not probabilities.
public struct Guess: Codable, Sendable, Hashable {
    public var name: String
    public var destination: String
    public var titleConfidence: Int
    public var destinationConfidence: Int
    public var reason: String
    public var aliases: [String]
    /// For TV: an existing library show folder this guess would merge into.
    public var existingShowPath: String?

    public init(name: String, destination: String, titleConfidence: Int, destinationConfidence: Int,
                reason: String, aliases: [String] = [], existingShowPath: String? = nil) {
        self.name = name; self.destination = destination
        self.titleConfidence = titleConfidence; self.destinationConfidence = destinationConfidence
        self.reason = reason; self.aliases = aliases; self.existingShowPath = existingShowPath
    }

    public func passes(threshold: Int) -> Bool {
        titleConfidence > threshold && destinationConfidence > threshold
    }
}

public struct QueueItem: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// The unit root (a file, a download folder, or the parent of grouped episodes).
    public var path: String
    /// Grouped episode files or season folders, when the unit is not a single tree.
    public var paths: [String]
    public var sources: [String]
    public var size: Int64
    public var modified: Date
    public var reviewType: ReviewType
    public var episodeCount: Int
    public var seriesEvidence: String?
    public var reason: String
    public var guesses: [Guess]
    /// Set when automatic organization was attempted and blocked (collision, duplicate, …).
    public var blockedReason: String?

    public var sourcePaths: [String] { paths.isEmpty ? [path] : paths }
    public var sourceURLs: [URL] { sourcePaths.map { URL(fileURLWithPath: $0) } }
}

public enum ReportState: String, Codable, Sendable {
    case complete = "Complete"
    case needsAttention = "Needs attention"
    case error = "Error"
    case downloading = "Downloading"
}

public struct Report: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64?
    public var time: Date
    public var type: String
    public var detail: String
    public var state: ReportState

    public init(id: Int64? = nil, time: Date = Date(), type: String, detail: String, state: ReportState) {
        self.id = id; self.time = time; self.type = type; self.detail = detail; self.state = state
    }
}
