import Foundation
import OrganizerCore

/// Which controls may be pressed to get rid of a Quark pop-up (a "share updated" notice, a promotion, a tip).
/// Pure rules, kept apart from the Accessibility driver so they can be tested.
///
/// The rule of thumb: only ever press something that *closes*. Anything that opens, buys, downloads,
/// confirms or shows more is never pressed, even inside a pop-up.
public enum PopupRules {
    /// Words on buttons that start, buy, open or confirm something. A control carrying any of them is never
    /// pressed by the pop-up closer, even if it also says 关闭.
    public static let forbidden = ["下载", "确定", "确认", "开通", "购买", "支付", "立即", "升级", "会员", "领取",
                                   "查看", "去看", "打开", "前往", "继续", "开始", "允许", "同意", "登录", "保存", "转存",
                                   "删除", "分享", "试用", "抢", "免费", "OK", "Open", "Buy", "Download"]

    /// Accessibility subroles/roles that mark a dialog.
    static let dialogSubroles: Set<String> = ["AXDialog", "AXSystemDialog", "AXFloatingWindow",
                                              "AXApplicationDialog", "AXApplicationAlertDialog"]

    public static func isDialog(role: String, subrole: String) -> Bool {
        role == "AXSheet" || dialogSubroles.contains(subrole)
    }

    /// True if a control with these labels is a safe "close this pop-up" control.
    public static func isCloseControl(labels: [String], closeLabels: [String]) -> Bool {
        let ls = labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !ls.isEmpty else { return false }
        if ls.contains(where: { l in forbidden.contains { l.localizedCaseInsensitiveContains($0) } }) { return false }
        // Short labels (×, 关闭) must match exactly or be the whole word; longer ones may sit in a longer label
        // ("我知道了" in "好的，我知道了") — but the label as a whole must stay short, so a sentence of text is not a button.
        return ls.contains { l in
            closeLabels.contains { c in l == c || (c.count >= 2 && l.count <= c.count + 6 && l.contains(c)) }
        }
    }

    /// True if a "don't show this again" checkbox should be ticked.
    public static func isDontShowAgain(labels: [String], dontShowLabels: [String]) -> Bool {
        labels.contains { l in dontShowLabels.contains { l.contains($0) } && l.count <= 20 }
    }

    /// An icon-only close button: small, unlabeled, in the top-right corner of the pop-up.
    public static func isCornerCloseIcon(button: CGRect, popup: CGRect) -> Bool {
        guard button.width > 4, button.width <= 48, button.height > 4, button.height <= 48 else { return false }
        return button.maxX >= popup.maxX - 64 && button.minY <= popup.minY + 64 && popup.contains(CGPoint(x: button.midX, y: button.midY))
    }

    /// The real main window among Quark's windows: the largest one. A pop-up window can be the one macOS
    /// marks as "main", so that flag is not trusted.
    public static func mainWindowIndex(frames: [CGRect?]) -> Int? {
        frames.indices.filter { frames[$0] != nil }.max { area(frames[$0]!) < area(frames[$1]!) }
    }

    /// Windows smaller than this are tooltips or menus, not pop-ups.
    public static func isPopupSized(_ f: CGRect) -> Bool { f.width >= 160 && f.height >= 80 }

    static func area(_ f: CGRect) -> CGFloat { f.width * f.height }
}
