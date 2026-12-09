import Foundation
import Testing
@testable import OrganizerCore
@testable import QuarkAdapter

@Suite struct PopupRulesTests {
    let close = QuarkConfig().popupCloseLabels
    let dontShow = QuarkConfig().popupDontShowLabels

    @Test func closesWithCloseTypeButtons() {
        for l in ["关闭", "×", "我知道了", "好的，我知道了", "以后再说", "跳过", "残忍拒绝", "Close"] {
            #expect(PopupRules.isCloseControl(labels: [l], closeLabels: close), "\(l)")
        }
    }

    @Test func neverPressesButtonsThatBuyOpenOrDownload() {
        for l in ["立即开通", "查看更新", "去看看", "下载", "确定", "开通会员", "免费领取", "立即升级", "关闭并下载", "开始下载", "取消下载",
                  "转存到我的网盘", "OK"] {
            #expect(!PopupRules.isCloseControl(labels: [l], closeLabels: close), "\(l)")
        }
        #expect(!PopupRules.isCloseControl(labels: [], closeLabels: close))
    }

    @Test func aSentenceIsNotACloseButton() {
        #expect(!PopupRules.isCloseControl(labels: ["你转存的分享有更新，以后再说也可以在消息中心查看全部内容"], closeLabels: close))
    }

    @Test func ticksDontShowAgain() {
        #expect(PopupRules.isDontShowAgain(labels: ["不再提示"], dontShowLabels: dontShow))
        #expect(PopupRules.isDontShowAgain(labels: ["今日不再弹出"], dontShowLabels: dontShow))
        #expect(!PopupRules.isDontShowAgain(labels: ["自动下载"], dontShowLabels: dontShow))
    }

    @Test func cornerIconOnlyInTopRight() {
        let popup = CGRect(x: 400, y: 200, width: 480, height: 320)
        #expect(PopupRules.isCornerCloseIcon(button: CGRect(x: 840, y: 212, width: 24, height: 24), popup: popup))
        #expect(!PopupRules.isCornerCloseIcon(button: CGRect(x: 420, y: 212, width: 24, height: 24), popup: popup), "top-left")
        #expect(!PopupRules.isCornerCloseIcon(button: CGRect(x: 840, y: 480, width: 24, height: 24), popup: popup), "bottom-right")
        #expect(!PopupRules.isCornerCloseIcon(button: CGRect(x: 700, y: 210, width: 170, height: 40), popup: popup), "wide button")
    }

    @Test func mainWindowIsTheLargestNotThePopup() {
        let main = CGRect(x: 0, y: 0, width: 1200, height: 800), popup = CGRect(x: 400, y: 300, width: 420, height: 260)
        #expect(PopupRules.mainWindowIndex(frames: [popup, main]) == 1)
        #expect(PopupRules.mainWindowIndex(frames: [nil, main, popup]) == 1)
        #expect(PopupRules.mainWindowIndex(frames: []) == nil)
        #expect(!PopupRules.isPopupSized(CGRect(x: 0, y: 0, width: 90, height: 24)), "tooltip")
        #expect(PopupRules.isPopupSized(popup))
    }

    @Test func dialogsAreRecognized() {
        #expect(PopupRules.isDialog(role: "AXGroup", subrole: "AXApplicationDialog"))
        #expect(PopupRules.isDialog(role: "AXSheet", subrole: ""))
        #expect(!PopupRules.isDialog(role: "AXGroup", subrole: ""))
    }

    @Test func oldSettingsGetPopupDefaults() throws {
        let c = try JSONDecoder().decode(QuarkConfig.self, from: Data(#"{"dryRun":false}"#.utf8))
        #expect(c.dismissPopups && c.popupCloseLabels.contains("关闭") && !c.dryRun)
    }
}
