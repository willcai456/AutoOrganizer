import Foundation
import OrganizerCore
import QuarkAdapter
import AppKit
_ = NSApplication.shared  // initialize the window-server connection (needed for screenshots)

// Usage:
//   QuarkProbe map <out.txt>          dump Quark's Accessibility tree (no clicks)
//   QuarkProbe open|reopen <out.txt> open the share folder (reopen: from the top of Home first). No downloads.
//   QuarkProbe select "<name>,<name>"  tick those share rows, report, then untick. Never presses Download.
//   QuarkProbe peek "<name>"          list one share subfolder and return. Read-only.
//   QuarkProbe dryrun <screenshotdir> Home → share folder → refresh → read → decide. Never downloads.
let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: QuarkProbe map|dryrun <path>"); exit(2) }
let log: @Sendable (String) -> Void = { print("•", $0) }
var qc = QuarkConfig()
qc.dryRun = true
qc.saveAuditScreenshots = args[1] == "dryrun"
let sema = DispatchSemaphore(value: 0)
Task {
    do {
        switch args[1] {
        case "map":
            let driver = QuarkDriver(config: qc, auditFolder: nil, log: log)
            let text = try await driver.dumpTree()
            try text.write(toFile: args[2], atomically: true, encoding: .utf8)
            print("wrote \(text.split(separator: "\n").count) lines")
        case "open", "reopen":
            let driver = QuarkDriver(config: qc, auditFolder: nil, log: log)
            _ = try await driver.acquire()
            if args[1] == "reopen" { try await driver.goToFilesRoot() }
            try await driver.openShareFolder()
            let text = try await driver.dumpTree()
            try text.write(toFile: args[2], atomically: true, encoding: .utf8)
            print("wrote map after opening share folder")
        case "dryrun":
            let driver = QuarkDriver(config: qc, auditFolder: URL(fileURLWithPath: args[2]), log: log)
            _ = try await driver.acquire()
            try await driver.openShareFolder()
            try await driver.refresh()
            let rows = try await driver.readListing()
            print("ROWS \(rows.count)")
            for r in rows { print("ROW", r.name, "|", r.kind, r.hasUpdateBadge ? "(更新)" : "") }
            let d = await QuarkPlanner(config: AppConfig.starter).decide(rows: rows, seen: [:])
            for x in d { print("DECIDE", x.verdict.rawValue, x.row.name, "—", x.why) }
        case "select":
            // Tick the given rows (comma-separated in args[2]), report, then untick. Never presses Download.
            let driver = QuarkDriver(config: qc, auditFolder: nil, log: log)
            _ = try await driver.acquire()
            try await driver.openShareFolder()
            let names = args[2].split(separator: ",").map(String.init)
            do {
                let (sel, rem) = try await driver.selectRows(names)
                print("SELECTED", sel, "NOT FOUND", rem.sorted())
            } catch { print("SELECT ERROR:", error.localizedDescription) }
            try await driver.clearSelection()
            print("cleared")
        case "peek":
            // Look inside one share subfolder and come back. Read-only.
            let driver = QuarkDriver(config: qc, auditFolder: nil, log: log)
            _ = try await driver.acquire()
            try await driver.openShareFolder()
            for r in try await driver.readListing() { print("SHARE ROW", r.name, "|", r.kind, "|", r.modified ?? "-", "→", r.normalizedTime() ?? "nil") }
            let inside = try await driver.readSubfolder(args[2])
            for r in inside { print("INSIDE", r.name, "|", r.kind, "|", r.modified ?? "-", "key:", r.contentKey()) }
            print("back in share folder:", try await driver.readListing().count, "rows")
        default: print("unknown mode")
        }
    } catch { print("ERROR:", error.localizedDescription) }
    sema.signal()
}
sema.wait()
