import AppKit
import ApplicationServices
import OrganizerCore

public enum QuarkError: LocalizedError {
    case notTrusted, notInstalled(String), noWindow, step(String)
    public var errorDescription: String? {
        switch self {
        case .notTrusted: return "macOS has not granted Accessibility access. Allow AutoOrganizer in System Settings → Privacy & Security → Accessibility, then run the check again."
        case .notInstalled(let p): return "Quark was not found at \(p)."
        case .noWindow: return "Quark is running but has no window that responds to Accessibility; the share listing could not be checked."
        case .step(let m): return m
        }
    }
}

/// Drives the installed Quark Cloud Drive app through Accessibility, with visible actions only.
/// Each step verifies what it can see and fails loudly instead of guessing.
public final class QuarkDriver: @unchecked Sendable {
    let config: QuarkConfig
    let log: @Sendable (String) -> Void
    let audit: AuditCapture?
    private(set) var app: AXElement?
    private(set) var pid: pid_t = 0

    public init(config: QuarkConfig, auditFolder: URL?, log: @escaping @Sendable (String) -> Void) {
        self.config = config
        self.log = log
        self.audit = (config.saveAuditScreenshots && auditFolder != nil) ? AuditCapture(folder: auditFolder!) : nil
    }

    public static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    func matches(_ el: AXElement, _ labels: [String], exact: Bool = false) -> Bool {
        el.labels.contains { label in labels.contains { exact ? label == $0 : label.contains($0) } }
    }

    // MARK: Step 1 — acquire the app and a live window

    public func acquire() async throws -> AXElement {
        guard Self.isTrusted(prompt: true) else { throw QuarkError.notTrusted }
        let appURL = URL(fileURLWithPath: config.appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else { throw QuarkError.notInstalled(config.appPath) }
        let bundleID = Bundle(url: appURL)?.bundleIdentifier
        var running = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == appURL.standardizedFileURL || ($0.bundleIdentifier != nil && $0.bundleIdentifier == bundleID) }
        if running == nil {
            log("Launching Quark")
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            running = try await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
            await sleep(6)
        }
        guard let running else { throw QuarkError.notInstalled(config.appPath) }
        running.activate()
        pid = running.processIdentifier
        let app = AXElement.application(pid: pid)
        // Chromium/Electron apps only build their Accessibility tree when asked.
        app.set("AXManualAccessibility", kCFBooleanTrue)
        app.set("AXEnhancedUserInterface", kCFBooleanTrue)
        self.app = app
        for _ in 0..<20 {
            if let w = mainWindow(), w.frame != nil, !w.descendants(maxNodes: 50).isEmpty {
                await dismissPopups()
                await capture("acquired")
                return mainWindow() ?? w
            }
            await sleep(0.5)
        }
        throw QuarkError.noWindow
    }

    func mainWindow() -> AXElement? {
        guard let app else { return nil }
        let windows = app.windows
        // The largest window is Quark's main interface; a pop-up window may be the one macOS marks as main.
        if let i = PopupRules.mainWindowIndex(frames: windows.map(\.frame)) { return windows[i] }
        return windows.first { $0.string(kAXMainAttribute) == "1" } ?? windows.first
    }

    // MARK: Pop-ups

    /// Close Quark pop-ups that would cover the main window: separate pop-up windows and dialogs inside the
    /// main window ("share updated" notices, promotions, tips). Only close-type controls are pressed
    /// (see PopupRules). Never called between pressing Download and confirming it.
    func dismissPopups() async {
        guard config.dismissPopups, let app else { return }
        for _ in 0..<4 {
            guard let main = mainWindow() else { return }
            var closed = false
            for w in app.windows where w != main {
                guard let f = w.frame, PopupRules.isPopupSized(f) else { continue }   // tooltips and menus
                if await closePopup(w, frame: f, isWindow: true) { closed = true }
            }
            let dialogs = main.descendants(maxNodes: 6000).filter { PopupRules.isDialog(role: $0.role, subrole: $0.subrole) }
            for d in dialogs {
                guard let f = d.frame, f.width > 40, f.height > 40 else { continue }
                if await closePopup(d, frame: f, isWindow: false) { closed = true }
            }
            guard closed else { return }
            await sleep(0.8)
        }
    }

    /// Close one pop-up. Returns true if something was pressed.
    func closePopup(_ popup: AXElement, frame: CGRect, isWindow: Bool) async -> Bool {
        let inside = popup.descendants(maxNodes: 1500, maxDepth: 25)
        let text = inside.flatMap(\.labels).prefix(6).joined(separator: " ").prefix(80)
        // Tick "don't show again" first, so the same pop-up stays away.
        for el in inside where el.role == kAXCheckBoxRole as String && el.isChecked != true
            && PopupRules.isDontShowAgain(labels: el.labels + (el.parent.map { texts(in: $0) } ?? []), dontShowLabels: config.popupDontShowLabels) {
            if el.press() { log("Ticked “don't show again” on a Quark pop-up") }
        }
        let pressable: Set<String> = [kAXButtonRole as String, "AXLink", kAXStaticTextRole as String, kAXImageRole as String]
        var target = inside.first { pressable.contains($0.role) && PopupRules.isCloseControl(labels: $0.labels, closeLabels: config.popupCloseLabels) }
        if target == nil, isWindow, let close = popup.raw(kAXCloseButtonAttribute as String) {
            target = AXElement(close as! AXUIElement)
        }
        if target == nil {
            target = inside.first { $0.role == kAXButtonRole as String && $0.labels.isEmpty && $0.frame.map { PopupRules.isCornerCloseIcon(button: $0, popup: frame) } == true }
        }
        if let target {
            log("Closing a Quark pop-up (“\(text)”) with \(target.labels.first.map { "“\($0)”" } ?? "its close button")")
            await activate(target)
            await capture("popup-closed")
            return true
        }
        if isWindow {
            // Last resort for a separate pop-up window: Escape, sent to Quark only.
            log("Quark pop-up (“\(text)”) has no close button; sending Escape")
            for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 0x35, keyDown: down)?.postToPid(pid) }
            await sleep(0.5)
            return true
        }
        log("A Quark dialog is open (“\(text)”) but has no close button the app may press; leaving it")
        return false
    }

    func window() throws -> AXElement {
        guard let w = mainWindow() else { throw QuarkError.noWindow }
        return w
    }

    // MARK: Generic find / activate

    func find(_ labels: [String], roles: Set<String>? = nil, exact: Bool = false, in root: AXElement? = nil) throws -> [AXElement] {
        let base = try root ?? window()
        return base.descendants().filter { el in
            (roles == nil || roles!.contains(el.role)) && matches(el, labels, exact: exact)
        }
    }

    /// Press via Accessibility; fall back to a visible click at the element's centre.
    @discardableResult
    func activate(_ el: AXElement, double: Bool = false) async -> Bool {
        var target: AXElement? = el
        if !double {
            while let t = target {
                if t.actions.contains(kAXPressAction as String), t.press() { await sleep(0.8); return true }
                target = t.parent
                if t.role == kAXWindowRole as String { break }
            }
        }
        guard let f = el.frame, f.width > 0, await ensureFrontmost() else { return false }
        Pointer.click(at: CGPoint(x: f.midX, y: f.midY), double: double)
        await sleep(1.0)
        return true
    }

    /// macOS will not let a background process activate another app, so raise Quark through
    /// Accessibility and confirm it. No pointer event is ever sent unless Quark is frontmost.
    func ensureFrontmost() async -> Bool {
        guard let app else { return false }
        for _ in 0..<3 {
            app.set(kAXFrontmostAttribute, kCFBooleanTrue)
            mainWindow()?.perform(kAXRaiseAction)
            await sleep(0.5)
            if app.string(kAXFrontmostAttribute) == "1" { return true }
        }
        log("Quark could not be brought to the front (AXFrontmost=\(app.string(kAXFrontmostAttribute) ?? "nil"), pid \(pid)); no click was sent")
        return false
    }

    func pointer(_ action: () -> Void) async throws {
        guard await ensureFrontmost() else {
            throw QuarkError.step("Quark could not be brought to the front, so no click was sent. Nothing was changed.")
        }
        action()
    }

    /// Hover each unlabeled button and press the one whose tooltip matches (Quark's toolbar icons are unlabeled).
    func findByTooltip(_ labels: [String], among buttons: [AXElement]) async throws -> AXElement? {
        guard await ensureFrontmost() else { return nil }
        for b in buttons {
            guard let f = b.frame else { continue }
            Pointer.move(to: CGPoint(x: f.midX, y: f.midY))
            await sleep(1.2)
            // A tooltip is a text element that appears right next to the hovered button.
            // Tooltips live in their own small popup window, so search every Quark window.
            let near = (app?.windows ?? []).flatMap { $0.descendants(maxNodes: 4000) }.filter { t in
                guard let tf = t.frame, tf.height > 4, t.labels.contains(where: { l in labels.contains { l.contains($0) } }) else { return false }
                return abs(tf.midX - f.midX) < 120 && abs(tf.midY - f.midY) < 80
            }
            if !near.isEmpty { log("Found refresh by its tooltip"); return b }
        }
        return nil
    }

    // MARK: Step 2 — Home → 来自：分享

    public func openShareFolder() async throws {
        await dismissPopups()
        if let home = try find(config.homeLabels, exact: true).first {
            await activate(home)
            log("Opened Home")
        } else {
            log("No Home control found; continuing from the current view")
        }
        if inShareFolder() { log("Already in \(config.shareFolderName)"); return }
        // 首页 does not leave a folder Quark was left in (e.g. 全部 / 转存的内容 / …); the 全部 tab does.
        if try shareRowText() == nil, let tab = try find(config.rootLabels, roles: [kAXStaticTextRole as String], exact: true)
            .filter({ ancestor($0, role: kAXRowRole as String) == nil && ($0.frame?.height ?? 0) > 4 })
            .min(by: { ($0.frame?.minY ?? 0) < ($1.frame?.minY ?? 0) }) {
            await activate(tab)
            await sleep(1.0)
            log("Pressed the \(tab.value) tab to return to Home's file list")
        }
        // The share folder is a row in Home's file table. Pressing a row only *selects* it
        // (and reveals the Download toolbar), so open it with a visible double-click on its name.
        // Home shows recent files and tools above the file table, so on a short window the share row
        // can sit below the visible area. Scroll it into view before double-clicking it.
        guard let entry = try await revealShareRow() else {
            throw QuarkError.step("Could not find the “\(config.shareFolderName)” folder row in Quark Home, even after scrolling down. The share listing was not checked.")
        }
        for _ in 0..<2 where !inShareFolder() {
            await activate(entry, double: true)
            for _ in 0..<10 where !inShareFolder() { await sleep(0.5) }
        }
        guard inShareFolder() else {
            throw QuarkError.step("Double-clicked “\(config.shareFolderName)” but Quark's breadcrumb did not change to it. The share listing was not checked.")
        }
        await capture("share-folder")
        log("Opened \(config.shareFolderName)")
    }

    /// Dev helper: leave a subfolder by clicking the "文件" breadcrumb (back to Home's root list).
    public func goToFilesRoot() async throws {
        let crumbs = try find(["文件"], roles: [kAXStaticTextRole as String], exact: true)
            .filter { ancestor($0, role: kAXRowRole as String) == nil && ($0.frame?.height ?? 0) > 4 }
        guard let crumb = crumbs.first, let f = crumb.frame else { log("No 文件 breadcrumb"); return }
        try await pointer { Pointer.click(at: CGPoint(x: f.midX, y: f.midY)) }
        await sleep(1.5)
        if let w = mainWindow()?.frame {
            for _ in 0..<15 { Pointer.scroll(at: CGPoint(x: w.midX, y: w.maxY - 160), lines: 10) }
            await sleep(0.8)
        }
        log("Clicked 文件 breadcrumb and scrolled to top; share row frame: \(String(describing: try shareRowText()?.frame))")
    }

    /// The share row's name text, if present in the accessibility tree. Quark keeps rows below the
    /// visible area in the tree, clipped to the window edge with zero height.
    func shareRowText() throws -> AXElement? {
        try find([config.shareFolderName], roles: [kAXStaticTextRole as String], exact: true)
            .filter { ancestor($0, role: kAXRowRole as String) != nil && $0.frame != nil }
            .sorted { ($0.frame?.minY ?? 0) < ($1.frame?.minY ?? 0) }.first
    }

    /// True when the element's centre is comfortably inside the window (so a click lands on it).
    func isOnScreen(_ el: AXElement) -> Bool {
        guard let f = el.frame, f.height > 4, let w = mainWindow()?.frame else { return false }
        return f.midY > w.minY + 90 && f.midY < w.maxY - 20 && f.midX > w.minX && f.midX < w.maxX
    }

    /// Over the lower part of the page (the file table area), away from the side bar.
    func scrollPoint() -> CGPoint? {
        guard let w = mainWindow()?.frame else { return nil }
        return CGPoint(x: w.minX + w.width * 0.55, y: w.maxY - min(160, w.height * 0.25))
    }

    func scrollPageToTop() async {
        guard let point = scrollPoint(), await ensureFrontmost() else { return }
        // Quark (Chromium) ignores wheel events until it has seen the pointer arrive over the page.
        Pointer.move(to: point)
        await sleep(0.4)
        for _ in 0..<15 { Pointer.scroll(at: point, lines: 10); await sleep(0.03) }
        await sleep(0.6)
    }

    /// Find the share row and make sure it is visible: ask Accessibility to scroll it into view,
    /// then fall back to scrolling Home with the mouse wheel, from the top downwards.
    func revealShareRow() async throws -> AXElement? {
        if let e = try shareRowText(), isOnScreen(e) { return e }
        if let e = try shareRowText() {
            // Quark 7.4.5 only nudges a clipped row by a pixel here; kept because later versions may honour it.
            for target in [e, ancestor(e, role: kAXRowRole as String)].compactMap({ $0 }) { _ = target.perform("AXScrollToVisible") }
            await sleep(0.8)
            if let e = try shareRowText(), isOnScreen(e) { log("Scrolled \(config.shareFolderName) into view"); return e }
        }
        guard let point = scrollPoint(), await ensureFrontmost() else { return nil }
        await scrollPageToTop()
        for step in 1...30 {
            if let e = try shareRowText(), isOnScreen(e) {
                log("Scrolled Home to show \(config.shareFolderName) (\(step - 1) step(s))")
                await sleep(0.4)
                return try shareRowText() ?? e
            }
            // Small steps (one wheel step moved Home ~350pt at 4 lines) so the row is never skipped over.
            Pointer.scroll(at: point, lines: -2)
            await sleep(0.5)
        }
        return nil
    }

    /// The open folder shows in the breadcrumb as "文件 › 来自：分享" (the window title always says 首页).
    func inShareFolder() -> Bool { breadcrumb().last == config.shareFolderName }

    /// Inside a folder below 来自：分享 (the breadcrumb continues past it).
    func inShareSubfolder() -> Bool {
        let c = breadcrumb()
        guard let i = c.firstIndex(of: config.shareFolderName) else { return false }
        return i < c.count - 1
    }

    /// The breadcrumb texts left to right, e.g. ["文件", "来自：分享", "嫁金钗"]. Separators are images.
    func breadcrumb() -> [String] { breadcrumbElements().map(\.value) }

    func breadcrumbElements() -> [AXElement] {
        guard let all = mainWindow()?.descendants() else { return [] }
        let texts = all.filter { $0.role == kAXStaticTextRole as String && ($0.frame?.height ?? 0) > 4 && ancestor($0, role: kAXRowRole as String) == nil }
        // The root crumb: 文件 (Home's list) — the leftmost such text sitting on the same line as the share crumb.
        let shares = texts.filter { $0.value == config.shareFolderName }.compactMap(\.frame)
        guard let root = texts.filter({ $0.value == "文件" || config.rootLabels.contains($0.value) }).compactMap(\.frame)
            .first(where: { r in shares.contains { abs($0.midY - r.midY) < 6 && r.maxX <= $0.minX } }) else { return [] }
        return texts.filter { t in
            guard let f = t.frame else { return false }
            return abs(f.midY - root.midY) < 6 && f.minX >= root.minX - 1 && !t.value.trimmed.isEmpty && t.value.trimmed != "/"
        }.sorted { ($0.frame?.minX ?? 0) < ($1.frame?.minX ?? 0) }
    }

    func ancestor(_ el: AXElement, role: String, maxHops: Int = 12) -> AXElement? {
        var node = el.parent
        for _ in 0..<maxHops {
            guard let n = node else { return nil }
            if n.role == role { return n }
            node = n.parent
        }
        return nil
    }

    // MARK: Step 3 — explicit refresh

    public func refresh() async throws {
        await dismissPopups()
        let labelled = try find(config.refreshLabels).filter { $0.role == kAXButtonRole as String }
        // Quark's toolbar icons carry no label; their names only appear as hover tooltips.
        // Only unlabeled buttons on the same toolbar row as 上传文件 are hovered.
        let toolbarY = try find(["上传文件"], roles: [kAXButtonRole as String], exact: true).first?.frame?.midY
        let unlabeled = try window().descendants().filter { b in
            guard b.role == kAXButtonRole as String, b.labels.isEmpty, let f = b.frame, let y = toolbarY else { return false }
            return abs(f.midY - y) < 6
        }.sorted { ($0.frame?.minX ?? 0) > ($1.frame?.minX ?? 0) }   // refresh is usually rightmost
        log("Refresh candidates: toolbar y=\(toolbarY.map { String(Int($0)) } ?? "none"), unlabeled buttons at \(unlabeled.compactMap(\.frame).map { "(\(Int($0.midX)),\(Int($0.midY)))" }.joined(separator: " "))")
        var button = labelled.first
        if button == nil { button = try await findByTooltip(config.refreshLabels, among: unlabeled) }
        if button == nil, let rightmost = unlabeled.first {
            // Verified on Quark 7.4.5: the toolbar's unlabeled icons are 筛选, 排序 and, rightmost, 刷新.
            // None of them changes files, so this fallback is safe even if a future version reorders them.
            log("No tooltip appeared; using the rightmost toolbar icon as refresh")
            button = rightmost
        }
        guard let button, button.press() else {
            throw QuarkError.step("Could not find Quark's refresh button (no control showed a 刷新 tooltip). The listing was not refreshed, so no result was recorded.")
        }
        log("Pressed refresh")
        await sleep(3)
        await capture("refreshed")
    }

    // MARK: Step 4 — read the listing

    static let sizePattern = PyRegex(#"^\d+(?:\.\d+)?\s*(?:B|KB|MB|GB|TB|K|M|G|T)$"#, ignoreCase: true)
    static let datePattern = PyRegex(#"\d{4}[-/.年]\d{1,2}|\d{1,2}:\d{2}|^(?:今天|昨天|前天|\d+\s*(?:分钟|小时|天)前)"#)
    /// Once rows are ticked, Quark's header row reads "全选 已选中2项" instead of "文件名".
    static let selectionCount = PyRegex(#"已选(?:中|择)?\s*(\d+)\s*(?:项|个)"#)

    static func isHeader(_ name: String) -> Bool {
        let n = name.trimmed.casefolded
        return ["文件名", "名称", "全选", "name"].contains(n) || n.hasPrefix("全选") || n.hasPrefix("文件名") || selectionCount.search(n) != nil
    }

    /// The "已选中N项" count Quark shows in the header, or nil when nothing is selected / not shown.
    func selectedCountShown() throws -> Int? {
        // Quark splits it into separate texts: 全选 · 已选中 · 2 · 项. Join each one's parent cell.
        for el in try window().descendants() where el.role == kAXStaticTextRole as String && el.value.hasPrefix("已选") {
            let joined = (el.parent.map { texts(in: $0) } ?? [el.value]).joined()
            if let n = Self.selectionCount.search(joined)?.group(1), let v = Int(n) { return v }
        }
        return nil
    }

    static let kinds: Set<String> = ["文件夹", "视频", "视频文件", "图片", "文档", "音频", "压缩包", "其他", "folder", "video"]

    func listArea() throws -> AXElement? {
        let roles: Set<String> = [kAXTableRole as String, kAXOutlineRole as String, kAXListRole as String, "AXGrid"]
        return try window().descendants().filter { roles.contains($0.role) }
            .max { ($0.frame?.width ?? 0) * ($0.frame?.height ?? 0) < ($1.frame?.width ?? 0) * ($1.frame?.height ?? 0) }
    }

    struct VisibleRow { var row: QuarkRow; var checkbox: AXElement?; var element: AXElement }

    /// Rows are anchored on their checkbox: the nearest compact ancestor that also carries a name.
    func visibleRows() throws -> [VisibleRow] {
        let w = try window()
        let all = w.descendants()
        var rows: [VisibleRow] = []
        var seen = Set<String>()
        // Native tables first.
        var candidates = all.filter { $0.role == kAXRowRole as String }
        if candidates.isEmpty {
            candidates = all.filter { $0.role == kAXCheckBoxRole as String }.compactMap { box -> AXElement? in
                var node = box.parent
                for _ in 0..<5 {
                    guard let n = node, let f = n.frame else { return nil }
                    if f.height > 140 { return nil }
                    if !texts(in: n).isEmpty { return n }
                    node = n.parent
                }
                return nil
            }
        }
        for el in candidates {
            // A real file row has a checkbox; spacer rows and the "点击上传文件" hint row do not.
            let box = el.descendants(maxNodes: 200, maxDepth: 6).first { $0.role == kAXCheckBoxRole as String }
            guard let box, (el.frame?.height ?? 0) > 8 else { continue }
            if box.desc.casefolded == "select all" { continue }   // the header row's 全选 checkbox
            let cells = el.children.filter { $0.role == kAXCellRole as String }
            let name: String, kind: String
            var modified: String?
            if cells.count >= 4 {
                // Quark columns: [checkbox] [name] [size] [type] [modified]
                let nameTexts = texts(in: cells[1]).filter { $0.count > 0 && $0 != " " }
                guard !nameTexts.isEmpty else { continue }
                name = nameTexts.joined()
                kind = texts(in: cells[3]).first ?? ""
                if cells.count >= 5 { modified = texts(in: cells[4]).first }
            } else {
                let t = texts(in: el)
                kind = t.first { Self.kinds.contains($0.casefolded) } ?? ""
                let nameCandidates = t.filter { !Self.kinds.contains($0.casefolded) && !Self.sizePattern.fullMatch($0) && !Self.datePattern.matches($0) && $0 != "-" && $0.count > 1 }
                guard let n = nameCandidates.max(by: { $0.count < $1.count }) else { continue }
                name = n
                modified = t.first { Self.datePattern.matches($0) }
            }
            // Skip the header row ("文件名", or "全选 已选中2项" while rows are ticked).
            if Self.isHeader(name) || texts(in: el).contains(where: Self.isHeader) && cells.count < 4 && kind.isEmpty { continue }
            let row = QuarkRow(rawName: name, kind: kind, modified: modified)
            guard seen.insert(row.name).inserted else { continue }
            rows.append(VisibleRow(row: row, checkbox: box as AXElement?, element: el))
        }
        return rows
    }

    func texts(in el: AXElement) -> [String] {
        el.descendants(maxNodes: 300, maxDepth: 8)
            .filter { $0.role == kAXStaticTextRole as String || $0.role == kAXTextFieldRole as String || $0.role == kAXCellRole as String }
            .flatMap { [$0.value, $0.title, $0.desc] }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Read the whole listing, scrolling through virtualized lists. Requires two identical stable reads.
    public func readListing() async throws -> [QuarkRow] {
        await dismissPopups()
        var collected: [String: QuarkRow] = [:]
        var order: [String] = []
        func absorb(_ rows: [VisibleRow]) -> Int {
            var added = 0
            for r in rows where collected[r.row.name] == nil { collected[r.row.name] = r.row; order.append(r.row.name); added += 1 }
            return added
        }
        let first = try visibleRows()
        await sleep(1)
        let second = try visibleRows()
        guard first.map(\.row.name) == second.map(\.row.name) else {
            throw QuarkError.step("Quark's listing changed between two reads (still loading?). No result was recorded; try again.")
        }
        _ = absorb(second)
        if let area = try listArea(), let f = area.frame, !second.isEmpty, await ensureFrontmost() {
            for _ in 0..<40 {
                Pointer.scroll(at: CGPoint(x: f.midX, y: f.midY), lines: -8)
                await sleep(0.6)
                if absorb(try visibleRows()) == 0 { break }
            }
            for _ in 0..<40 { Pointer.scroll(at: CGPoint(x: f.midX, y: f.midY), lines: 20) }
            await sleep(0.8)
        }
        if collected.isEmpty {
            let empty = try !find(config.emptyStateLabels).isEmpty
            guard empty else {
                throw QuarkError.step("Quark refreshed, but no share rows could be read and no empty-folder message is visible. The listing was not verified, so “no new media” was not recorded.")
            }
            log("Share folder shows an explicit empty state")
        }
        await capture("listing")
        return order.compactMap { collected[$0] }
    }

    // MARK: Step 4b — look inside a remembered share folder

    /// From the 来自：分享 listing: open the named subfolder, read every row in it, and return to the listing.
    /// Read-only: nothing is ticked or downloaded.
    public func readSubfolder(_ name: String) async throws -> [QuarkRow] {
        await dismissPopups()
        let key = QuarkNames.key(name)
        guard let area = try listArea(), let f = area.frame else { throw QuarkError.step("No file list visible.") }
        var target: VisibleRow?
        for _ in 0..<40 {
            target = try visibleRows().first { QuarkNames.key($0.row.name) == key && ($0.element.frame?.height ?? 0) > 8 }
            if let t = target, let tf = t.element.frame, tf.midY > f.minY, tf.midY < f.maxY { break }
            target = nil
            guard await ensureFrontmost() else { break }
            Pointer.scroll(at: CGPoint(x: f.midX, y: f.midY), lines: -4)
            await sleep(0.5)
        }
        guard let target else { throw QuarkError.step("Could not find “\(name)” in \(config.shareFolderName) to look inside.") }
        // Double-click the name text (not the checkbox), like opening the share folder itself.
        let cells = target.element.children.filter { $0.role == kAXCellRole as String }
        let nameText = (cells.count >= 2 ? cells[1] : target.element).descendants(maxNodes: 200, maxDepth: 8).first {
            $0.role == kAXStaticTextRole as String && ($0.frame?.height ?? 0) > 4 && !$0.value.trimmed.isEmpty
        } ?? target.element
        guard let nf = nameText.frame else { throw QuarkError.step("“\(name)” has no position on screen.") }
        try await pointer { Pointer.click(at: CGPoint(x: nf.midX, y: nf.midY), double: true) }
        var inside = false
        for _ in 0..<12 {
            await sleep(0.5)
            if inShareSubfolder() { inside = true; break }
        }
        guard inside else { throw QuarkError.step("Double-clicked “\(name)” but Quark did not open it.") }
        await sleep(0.8)
        let rows: [QuarkRow]
        do { rows = try await readListing() } catch {
            try await backToShareFolder()
            throw error
        }
        try await backToShareFolder()
        log("Looked inside \(name): \(rows.count) item(s)")
        return rows
    }

    /// Click the 来自：分享 breadcrumb to leave a subfolder.
    func backToShareFolder() async throws {
        // Only the crumb on the breadcrumb line (Quark sometimes keeps another 来自：分享 label elsewhere).
        if let crumb = breadcrumbElements().first(where: { $0.value == config.shareFolderName }), let f = crumb.frame {
            try await pointer { Pointer.click(at: CGPoint(x: f.midX, y: f.midY)) }
            for _ in 0..<12 where !inShareFolder() { await sleep(0.5) }
        }
        if !inShareFolder() {
            // Fall back to Home → share folder.
            try await openShareFolder()
        }
        await sleep(0.8)
    }

    // MARK: Step 5 — select complete rows and press Download

    /// Tick each named row's checkbox (scrolling as needed), then press Download once.
    public func download(_ names: [String]) async throws -> [String] {
        let (selected, remaining) = try await selectRows(names)
        let buttons = try find(config.downloadLabels, roles: [kAXButtonRole as String], exact: true)
        guard let button = buttons.first, await activate(button) else {
            throw QuarkError.step("Selected \(selected.count) row(s) but could not find the Download button; nothing was downloaded.")
        }
        await sleep(1.5)
        // Some versions confirm the destination in a dialog.
        if let confirm = try? find(config.confirmLabels, roles: [kAXButtonRole as String], exact: true, in: app).first(where: { el in
            guard let w = mainWindow() else { return true }
            return !w.descendants(maxNodes: 4000).contains(el) || el.parent?.role == kAXSheetRole as String
        }) {
            await activate(confirm)
            log("Confirmed download dialog")
        }
        await capture("download-pressed")
        if !remaining.isEmpty { log("Rows not found for selection: \(remaining.sorted().joined(separator: ", "))") }
        return selected
    }

    /// Untick every visible row (used before selecting, and by the probe after a selection test).
    public func clearSelection() async throws {
        for r in try visibleRows() where r.checkbox?.isChecked == true {
            if !(r.checkbox?.press() ?? false), let f = r.checkbox?.frame { Pointer.click(at: CGPoint(x: f.midX, y: f.midY)) }
            await sleep(0.3)
        }
    }

    /// Tick exactly the named rows and confirm nothing else is ticked. Never presses Download.
    public func selectRows(_ names: [String]) async throws -> (selected: [String], remaining: Set<String>) {
        await dismissPopups()
        var remaining = Set(names)
        var selected: [String] = []
        let area = try listArea()
        // Never download something that happened to be selected already.
        for r in try visibleRows() where !remaining.contains(r.row.name) && r.checkbox?.isChecked == true {
            r.checkbox?.press()
            await sleep(0.3)
        }
        guard await ensureFrontmost() else { throw QuarkError.step("Quark could not be brought to the front; nothing was downloaded.") }
        for pass in 0..<40 where !remaining.isEmpty {
            for r in try visibleRows() where remaining.contains(r.row.name) {
                guard let box = r.checkbox else { continue }
                if box.isChecked != true {
                    if !box.press(), let f = box.frame { Pointer.click(at: CGPoint(x: f.midX, y: f.midY)) }
                    await sleep(0.4)
                }
                if box.isChecked == false { continue }   // nil = unknown state; trust the press
                remaining.remove(r.row.name); selected.append(r.row.name)
            }
            if remaining.isEmpty { break }
            guard let f = area?.frame else { break }
            Pointer.scroll(at: CGPoint(x: f.midX, y: f.midY), lines: -6)
            await sleep(0.6)
            if pass == 39 { break }
        }
        guard !selected.isEmpty else {
            throw QuarkError.step("Could not tick any row checkbox for: \(names.joined(separator: ", ")). Nothing was downloaded.")
        }
        await capture("selected")
        let stray = try visibleRows().filter { $0.checkbox?.isChecked == true && !selected.contains($0.row.name) }
        guard stray.isEmpty else {
            throw QuarkError.step("Other rows are also selected (\(stray.map(\.row.name).joined(separator: ", "))); Download was not pressed.")
        }
        // Cross-check with Quark's own count, which also covers ticked rows scrolled out of view.
        let shown = try selectedCountShown()
        log("Ticked \(selected.count) row(s); Quark shows \(shown.map { "已选中\($0)项" } ?? "no selection count")")
        if let shown, shown != selected.count {
            throw QuarkError.step("Quark says \(shown) item(s) are selected but the app ticked \(selected.count) (\(selected.joined(separator: ", "))); Download was not pressed.")
        }
        return (selected, remaining)
    }

    // MARK: Step 6 — verify in Transfers

    public func transfersMention(_ names: [String]) async throws -> Set<String> {
        guard let tab = try find(config.transferLabels).first else { return [] }
        await activate(tab)
        await sleep(1.5)
        await capture("transfers")
        let text = try window().descendants().flatMap(\.labels).joined(separator: "\n")
        return Set(names.filter { text.contains($0) || text.contains((($0 as NSString).deletingPathExtension)) })
    }

    // MARK: Diagnostics

    /// Full Accessibility map of Quark's window, for tuning labels on a new Quark version.
    public func dumpTree() async throws -> String {
        let w = try await acquire()
        var lines: [String] = []
        func walk(_ el: AXElement, _ depth: Int) {
            guard lines.count < 20000, depth < 45 else { return }
            lines.append(String(repeating: "  ", count: depth) + el.describe())
            for c in el.children { walk(c, depth + 1) }
        }
        walk(w, 0)
        return lines.joined(separator: "\n")
    }

    func capture(_ step: String) async {
        guard let audit, pid != 0 else { return }
        await audit.captureWindow(pid: pid, step: step, log: log)
    }
}
