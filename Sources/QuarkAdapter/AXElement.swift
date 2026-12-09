import ApplicationServices
import AppKit

/// Small, safe wrapper over the macOS Accessibility API.
public struct AXElement: Hashable, @unchecked Sendable {
    public let ref: AXUIElement
    public init(_ ref: AXUIElement) { self.ref = ref }

    public static func application(pid: pid_t) -> AXElement { AXElement(AXUIElementCreateApplication(pid)) }

    public static func == (a: AXElement, b: AXElement) -> Bool { CFEqual(a.ref, b.ref) }
    public func hash(into hasher: inout Hasher) { hasher.combine(CFHash(ref)) }

    func raw(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success else { return nil }
        return value
    }

    public func string(_ name: String) -> String? {
        guard let v = raw(name) else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let a = v as? NSAttributedString { return a.string }
        return nil
    }

    public var role: String { string(kAXRoleAttribute) ?? "" }
    public var subrole: String { string(kAXSubroleAttribute) ?? "" }
    public var title: String { string(kAXTitleAttribute) ?? "" }
    public var desc: String { string(kAXDescriptionAttribute) ?? "" }
    public var value: String { string(kAXValueAttribute) ?? "" }
    public var help: String { string(kAXHelpAttribute) ?? "" }
    public var identifier: String { string(kAXIdentifierAttribute) ?? "" }

    /// Every human-readable label this element carries.
    public var labels: [String] { [title, desc, value, help].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }

    public var children: [AXElement] {
        (raw(kAXChildrenAttribute) as? [AXUIElement])?.map(AXElement.init) ?? []
    }

    public var parent: AXElement? {
        guard let v = raw(kAXParentAttribute) else { return nil }
        return AXElement(v as! AXUIElement)
    }

    public var windows: [AXElement] { (raw(kAXWindowsAttribute) as? [AXUIElement])?.map(AXElement.init) ?? [] }

    public var frame: CGRect? {
        guard let p = raw(kAXPositionAttribute), let s = raw(kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    public var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(ref, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    @discardableResult
    public func perform(_ action: String) -> Bool { AXUIElementPerformAction(ref, action as CFString) == .success }

    @discardableResult
    public func press() -> Bool { perform(kAXPressAction) }

    @discardableResult
    public func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(ref, name as CFString, value) == .success
    }

    public var isChecked: Bool? {
        guard let v = raw(kAXValueAttribute) as? NSNumber else { return nil }
        return v.intValue != 0
    }

    /// Breadth-first descendants, bounded so a huge web view cannot hang a check.
    public func descendants(maxNodes: Int = 15000, maxDepth: Int = 40) -> [AXElement] {
        var out: [AXElement] = []
        var queue: [(AXElement, Int)] = [(self, 0)]
        var index = 0
        while index < queue.count, out.count < maxNodes {
            let (el, depth) = queue[index]; index += 1
            out.append(el)
            if depth < maxDepth { queue.append(contentsOf: el.children.map { ($0, depth + 1) }) }
        }
        return out
    }

    public func describe() -> String {
        var parts = [role]
        if !subrole.isEmpty { parts.append("[\(subrole)]") }
        for (k, v) in [("title", title), ("desc", desc), ("value", value), ("help", help), ("id", identifier)] where !v.isEmpty {
            parts.append("\(k)=\"\(v.prefix(120))\"")
        }
        if let f = frame { parts.append("frame=(\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height)))") }
        let acts = actions.filter { $0 != kAXShowMenuAction as String && $0 != "AXScrollToVisible" }
        if !acts.isEmpty { parts.append("actions=\(acts.joined(separator: ","))") }
        return parts.joined(separator: " ")
    }
}

/// Visible pointer input, used only when an element offers no Accessibility action.
enum Pointer {
    static func click(at point: CGPoint, right: Bool = false, double: Bool = false) {
        let src = CGEventSource(stateID: .hidSystemState)
        let (down, up, button): (CGEventType, CGEventType, CGMouseButton) = right ? (.rightMouseDown, .rightMouseUp, .right) : (.leftMouseDown, .leftMouseUp, .left)
        for clickIndex in 1...(double ? 2 : 1) {
            let d = CGEvent(mouseEventSource: src, mouseType: down, mouseCursorPosition: point, mouseButton: button)
            let u = CGEvent(mouseEventSource: src, mouseType: up, mouseCursorPosition: point, mouseButton: button)
            d?.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            u?.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            d?.post(tap: .cghidEventTap); u?.post(tap: .cghidEventTap)
            usleep(60_000)
        }
    }

    static func move(to point: CGPoint) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    static func scroll(at point: CGPoint, lines: Int32) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
    }
}
