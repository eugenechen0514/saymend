import CoreGraphics
import Foundation
import SaymendCore

/// 全域熱鍵監聽（規格 §3.1）：CGEventTap 監聽 flagsChanged（修飾鍵）與 keyDown（Esc）。
/// 需要輔助功能權限。聽寫中吞掉 Esc，避免傳進目標 App。
///
/// 按住、點按兩組熱鍵各由一個 `HotkeyGestureRecognizer` 解讀（設計 docs/superpowers/specs/2026-12-02-hotkey-modes-design.md）；
/// 每個事件兩個都餵，一般按鍵與滑鼠按下當成「其他輸入」（快捷鍵判斷）。
final class HotkeyMonitor {
    var onHoldBegan: ((TimeInterval) -> Void)?
    var onHoldEnded: ((TimeInterval) -> Void)?
    var onHoldCancelled: ((TimeInterval) -> Void)?
    var onToggle: ((TimeInterval) -> Void)?
    var onEscape: (() -> Void)?
    /// 使用者手動活動（非自家合成的 keyDown、滑鼠按下）；只在 isCapturing() 時發出
    var onUserActivity: ((TimeInterval) -> Void)?
    /// 判斷滑鼠事件位置（CG 全域座標，原點左上、Y 向下）是否落在自家 HUD 面板上。
    /// 落在自家 HUD 上的點擊要交給 HUD 的復原按鈕處理，不能當成使用者活動而把 session 封存
    /// （否則延續窗／鎖定聽寫下點「復原」會先觸發 archiveSession，隨後的 undoRequested 變 no-op，
    /// 直接違反規格 §3.3 HUD 常駐復原）。
    var isEventOnOwnHUD: ((CGPoint) -> Bool)?

    /// 目前的（按住, 點按）設定；每個事件都讀一次，設定頁改了立刻生效
    private let bindings: () -> (hold: HotkeyBinding, toggle: HotkeyBinding)
    private let isCapturing: () -> Bool
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var holdRecognizer = HotkeyGestureRecognizer(role: .hold, binding: HotkeyBinding(trigger: .off, key: .rightCommand))
    private var toggleRecognizer = HotkeyGestureRecognizer(role: .toggle, binding: HotkeyBinding(trigger: .off, key: .rightOption))

    private static let escapeKeyCode: Int64 = 53

    init(bindings: @escaping () -> (hold: HotkeyBinding, toggle: HotkeyBinding), isCapturing: @escaping () -> Bool) {
        self.bindings = bindings
        self.isCapturing = isCapturing
    }

    enum HotkeyError: Error { case tapCreationFailed }

    func start() throws {
        let mask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)   // 中鍵／側鍵（部分 App 支援中鍵貼上）
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                return monitor.handle(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            throw HotkeyError.tapCreationFailed   // 幾乎必是輔助功能權限未授予
        }
        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        // 剪貼簿的短暫同步等待跑在私有 mode（issue #42）：tap 也掛進去，等待期間事件照流、時間戳不被拖晚，
        // 我們自己送出的合成 Cmd+V／Cmd+C 也才送得到目標 App。
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, EventTapFriendlyWait.mode)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, EventTapFriendlyWait.mode)
        }
        tap = nil
        runLoopSource = nil
    }

    /// 滑鼠按下是否算「使用者手動活動」：需在擷取中（聽寫或延續窗），且不是落在自家 HUD 上的點擊。
    /// 抽成獨立方法以利單元測試涵蓋「點自家 HUD 復原鈕不得觸發封存」這條接線。
    func shouldEmitUserActivityForMouse(at location: CGPoint) -> Bool {
        guard isCapturing() else { return false }
        if isEventOnOwnHUD?(location) == true { return false }
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let now = Date().timeIntervalSinceReferenceDate
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }   // 系統暫停 tap 時自動復活
            // 暫停期間的放開事件可能漏掉：按住中一律當成放開，否則麥克風會一直開著
            dispatch(holdRecognizer.reset(at: now))
            dispatch(toggleRecognizer.reset(at: now))
            return Unmanaged.passUnretained(event)
        case .flagsChanged:
            syncBindings()
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags.rawValue
            dispatch(holdRecognizer.flagsChanged(keyCode: keyCode, flags: flags, at: now))
            dispatch(toggleRecognizer.flagsChanged(keyCode: keyCode, flags: flags, at: now))
            return Unmanaged.passUnretained(event)
        case .keyDown:
            // 自家合成事件不算使用者活動（Global Constraints：避免自我凍結），也不算打斷熱鍵
            if event.getIntegerValueField(.eventSourceUserData) == KeystrokeInserter.syntheticMarker {
                return Unmanaged.passUnretained(event)
            }
            otherInput(at: now)
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == Self.escapeKeyCode, isCapturing() {
                DispatchQueue.main.async { self.onEscape?() }
                return nil   // 吞掉 Esc，不讓目標 App 收到
            }
            if isCapturing() {
                DispatchQueue.main.async { self.onUserActivity?(now) }
            }
            return Unmanaged.passUnretained(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // 點自家 HUD（復原鈕）不算打斷：按住熱鍵時點復原不該把錄音丟掉
            guard isEventOnOwnHUD?(event.location) != true else { return Unmanaged.passUnretained(event) }
            otherInput(at: now)
            if shouldEmitUserActivityForMouse(at: event.location) {
                DispatchQueue.main.async { self.onUserActivity?(now) }
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// 設定改了就換新的辨識器（進行中的手勢放棄；按住中的話先當成放開，麥克風不漏開）
    private func syncBindings() {
        let current = bindings()
        let toggle = HotkeyBinding.effectiveToggle(hold: current.hold, toggle: current.toggle)
        let now = Date().timeIntervalSinceReferenceDate
        if holdRecognizer.binding != current.hold {
            dispatch(holdRecognizer.reset(at: now))
            holdRecognizer = HotkeyGestureRecognizer(role: .hold, binding: current.hold)
        }
        if toggleRecognizer.binding != toggle {
            toggleRecognizer = HotkeyGestureRecognizer(role: .toggle, binding: toggle)
        }
    }

    private func otherInput(at t: TimeInterval) {
        dispatch(holdRecognizer.otherInput(at: t))
        dispatch(toggleRecognizer.otherInput(at: t))
    }

    private func dispatch(_ action: HotkeyGestureRecognizer.Action?) {
        guard let action else { return }
        DispatchQueue.main.async {
            switch action {
            case .holdBegan(let t): self.onHoldBegan?(t)
            case .holdEnded(let t): self.onHoldEnded?(t)
            case .holdCancelled(let t): self.onHoldCancelled?(t)
            case .toggle(let t): self.onToggle?(t)
            }
        }
    }
}
