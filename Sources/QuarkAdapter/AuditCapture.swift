import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Saves a screenshot of Quark's window at each step so every check can be audited afterwards.
/// Needs Screen Recording permission; a missing permission is logged once and never fails a check.
public final class AuditCapture: @unchecked Sendable {
    let folder: URL
    let runFolder: URL
    private var warned = false

    public init(folder: URL) {
        self.folder = folder
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        runFolder = folder.appendingPathComponent(stamp)
        Self.prune(folder, keep: 40)
    }

    public var path: URL { runFolder }

    static func prune(_ folder: URL, keep: Int) {
        let runs = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in runs.dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
    }

    func captureWindow(pid: pid_t, step: String, log: @Sendable (String) -> Void) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let window = content.windows.filter({ $0.owningApplication?.processID == pid && $0.frame.width > 200 })
                .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let cfg = SCStreamConfiguration()
            cfg.width = Int(window.frame.width * 2); cfg.height = Int(window.frame.height * 2)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            try FileManager.default.createDirectory(at: runFolder, withIntermediateDirectories: true)
            let url = runFolder.appendingPathComponent("\(step).png")
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        } catch {
            if !warned { warned = true; log("Audit screenshots unavailable (\(error.localizedDescription)); allow Screen Recording for AutoOrganizer to keep them.") }
        }
    }
}
