import Foundation

public enum Schedule {
    /// Next check slot strictly after `date`: every `intervalMinutes` from first to last minute of day, in the configured time zone.
    public static func next(after date: Date, config: ScheduleConfig) -> Date? {
        guard config.intervalMinutes > 0, let tz = TimeZone(identifier: config.timeZone) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let startOfDay = cal.startOfDay(for: date)
        for dayOffset in 0...1 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: startOfDay) else { continue }
            for minute in stride(from: config.firstMinuteOfDay, through: config.lastMinuteOfDay, by: config.intervalMinutes) {
                if let candidate = cal.date(byAdding: .minute, value: minute, to: day), candidate > date { return candidate }
            }
        }
        return nil
    }
}

/// Live status helpers shown on the dashboard.
public enum StatusProbe {
    public struct Emby: Sendable { public var connected: Bool; public var server: String; public var version: String; public var error: String? }

    public static func emby(baseURL: String) async -> Emby {
        guard let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/emby/System/Info/Public") else {
            return Emby(connected: false, server: "Emby", version: "", error: "Invalid Emby URL")
        }
        var request = URLRequest(url: url, timeoutInterval: 2.5)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return Emby(connected: true, server: info["ServerName"] as? String ?? "Emby", version: info["Version"] as? String ?? "", error: nil)
        } catch {
            return Emby(connected: false, server: "Emby", version: "", error: error.localizedDescription)
        }
    }

    public struct Transfer: Sendable, Hashable { public var filename: String; public var receivedBytes: Int64 }

    /// Every active `.qkdownloading` file in the Quark download folder.
    public static func quarkTransfers(in folder: URL) -> [Transfer] {
        var out: [Transfer] = []
        for entry in MediaFS.walk(folder) {
            for name in entry.files where name.hasSuffix(".qkdownloading") {
                let size = MediaFS.stat(entry.directory.appendingPathComponent(name))?.size ?? 0
                out.append(Transfer(filename: String(name.dropLast(".qkdownloading".count)), receivedBytes: size))
            }
        }
        return out.sorted { $0.filename.casefolded < $1.filename.casefolded }
    }
}
