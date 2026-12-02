import Foundation

/// 可當聽寫熱鍵的修飾鍵（規格 §3.1；設計見 docs/superpowers/specs/2026-12-02-hotkey-modes-design.md）。
/// 修飾鍵無法用 RegisterEventHotKey 註冊，一律走 CGEventTap 的 flagsChanged。
public enum ModifierKey: String, CaseIterable, Codable, Sendable {
    case leftCommand
    case rightCommand
    case leftOption
    case rightOption
    case leftControl
    case rightControl
    case fn

    /// 點按模式可選的按鍵：Fn 單按會觸發系統的 🌐 動作（表情符號／切換輸入法），只開放給按住模式
    public static let toggleChoices: [ModifierKey] = allCases.filter { $0 != .fn }

    /// `kVK_*` 虛擬鍵碼（flagsChanged 事件的 keyboardEventKeycode）
    public var keyCode: Int64 {
        switch self {
        case .leftCommand: return 55
        case .rightCommand: return 54
        case .leftOption: return 58
        case .rightOption: return 61
        case .leftControl: return 59
        case .rightControl: return 62
        case .fn: return 63
        }
    }

    /// 這顆鍵按著時 `CGEventFlags.rawValue` 會帶的位元。左右兩側用 device-dependent flag（IOLLEvent.h 的
    /// `NX_DEVICE*KEYMASK`）區分——通用的 `.maskCommand` 在左右同時按著時分不出放開的是哪一顆。
    /// Fn 沒有左右，用 `NX_SECONDARYFNMASK`（`.maskSecondaryFn`）。
    public var deviceFlag: UInt64 {
        switch self {
        case .leftCommand: return 0x0000_0008
        case .rightCommand: return 0x0000_0010
        case .leftOption: return 0x0000_0020
        case .rightOption: return 0x0000_0040
        case .leftControl: return 0x0000_0001
        case .rightControl: return 0x0000_2000
        case .fn: return 0x0080_0000
        }
    }

    public var displayName: String {
        switch self {
        case .leftCommand: return "左 Command"
        case .rightCommand: return "右 Command"
        case .leftOption: return "左 Option"
        case .rightOption: return "右 Option"
        case .leftControl: return "左 Control"
        case .rightControl: return "右 Control"
        case .fn: return "Fn（🌐）"
        }
    }
}

/// 熱鍵怎麼觸發：關閉、單擊、雙擊。按住模式的「單擊」是按住、「雙擊」是點一下再按住（見 `holdDisplayName`）。
public enum HotkeyTrigger: String, CaseIterable, Codable, Sendable {
    case off
    case single
    case double

    /// 按住模式（按下錄、放開停）的設定頁文字
    public var holdDisplayName: String {
        switch self {
        case .off: return "關閉"
        case .single: return "按住"
        case .double: return "點一下再按住"
        }
    }

    /// 點按模式（第一次開、第二次關）的設定頁文字
    public var toggleDisplayName: String {
        switch self {
        case .off: return "關閉"
        case .single: return "點一下"
        case .double: return "點兩下"
        }
    }
}

/// 一組熱鍵設定。觸發為 `.off` 時仍保留按鍵，設定頁切回來不用重選。
public struct HotkeyBinding: Equatable, Sendable {
    public var trigger: HotkeyTrigger
    public var key: ModifierKey

    public init(trigger: HotkeyTrigger, key: ModifierKey) {
        self.trigger = trigger
        self.key = key
    }

    public var isEnabled: Bool { trigger != .off }

    /// UserDefaults 的儲存格式：`"<trigger>:<key>"`，例如 `"double:leftOption"`
    public var storageValue: String { "\(trigger.rawValue):\(key.rawValue)" }

    public init?(storageValue: String) {
        let parts = storageValue.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let trigger = HotkeyTrigger(rawValue: String(parts[0])),
              let key = ModifierKey(rawValue: String(parts[1])) else { return nil }
        self.init(trigger: trigger, key: key)
    }

    /// 兩組熱鍵都啟用且用同一顆鍵：同一串按鍵會同時被兩邊解讀（例如按住右 Cmd 與點一下右 Cmd），無法並存。
    /// 這時點按熱鍵不生效（`effectiveToggle`），設定頁顯示警告。
    public static func conflicts(hold: HotkeyBinding, toggle: HotkeyBinding) -> Bool {
        hold.isEnabled && toggle.isEnabled && hold.key == toggle.key
    }

    /// 實際生效的點按熱鍵：與按住熱鍵衝突、或選了點按模式不開放的 Fn 時當成關閉
    public static func effectiveToggle(hold: HotkeyBinding, toggle: HotkeyBinding) -> HotkeyBinding {
        guard !conflicts(hold: hold, toggle: toggle), ModifierKey.toggleChoices.contains(toggle.key) else {
            return HotkeyBinding(trigger: .off, key: toggle.key)
        }
        return toggle
    }
}
