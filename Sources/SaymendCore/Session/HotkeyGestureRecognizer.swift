import Foundation

/// 把修飾鍵的按下／放開解讀成聽寫熱鍵的動作（設計：docs/superpowers/specs/2026-12-02-hotkey-modes-design.md §3）。
///
/// 純狀態機：輸入是 flagsChanged（keyCode＋flags 原始值）與「其他輸入」（一般按鍵、滑鼠按下），時間由呼叫端傳入。
/// 一個辨識器只管一組熱鍵；App 端對按住、點按各建一個，每個事件兩個都餵。
///
/// 「乾淨」的按壓＝按下時沒有按著別的修飾鍵、按著期間也沒有其他輸入。只有乾淨的按壓能構成點按。
/// 按住錄音剛開始（`holdInterruptWindow` 內）就出現其他輸入＝快捷鍵（例如左 Cmd 當熱鍵時的 ⌘C），取消；
/// 之後才出現的不理會——那時使用者已經在說話，丟掉會吃掉整段話（批次引擎錄音中沒有任何定稿，無從判斷說了沒有）。
public struct HotkeyGestureRecognizer: Sendable {
    public enum Role: Sendable {
        /// 按下錄、放開停
        case hold
        /// 第一次開、第二次關
        case toggle
    }

    public enum Action: Equatable, Sendable {
        /// 按住熱鍵按下（雙擊為第二下按下）：開始錄音
        case holdBegan(at: TimeInterval)
        /// 按住熱鍵放開：結束錄音
        case holdEnded(at: TimeInterval)
        /// 按住不到 `tapMaxDuration`、或按下後 `holdInterruptWindow` 內有其他輸入：誤觸或快捷鍵，丟棄這次錄音
        case holdCancelled(at: TimeInterval)
        /// 點按熱鍵觸發：開始或結束鎖定聽寫
        case toggle(at: TimeInterval)
    }

    /// 一下點按的最長按壓時間；按住模式短於它的按壓當成誤觸
    public static let tapMaxDuration: TimeInterval = 0.3
    /// 雙擊：第一下放開到第二下按下的最長間隔
    public static let doubleTapMaxGap: TimeInterval = 0.4
    /// 按住錄音開始後多久內出現其他輸入算快捷鍵（取消）；超過就當使用者在說話，不理會
    public static let holdInterruptWindow: TimeInterval = 1.0

    /// 判斷「按著別的修飾鍵」用的位元：左右 Command／Option／Control／Shift（device-dependent flag）。
    /// 刻意不含 Fn 與 Caps Lock：Fn 位元也會出現在方向鍵、功能鍵事件上，Caps Lock 是鎖定狀態而非按著。
    static let otherModifierMask: UInt64 =
        ModifierKey.allCases.filter { $0 != .fn }.reduce(0) { $0 | $1.deviceFlag } | shiftFlags.left | shiftFlags.right
    private static let shiftFlags = (left: UInt64(0x0000_0002), right: UInt64(0x0000_0004))
    /// 其他修飾鍵的 keyCode → 按著時的 flag：用來判斷 flagsChanged 是「別的修飾鍵按下」（算其他輸入）還是放開
    private static let modifierFlagByKeyCode: [Int64: UInt64] = {
        var table = Dictionary(uniqueKeysWithValues: ModifierKey.allCases.map { ($0.keyCode, $0.deviceFlag) })
        table[56] = shiftFlags.left
        table[60] = shiftFlags.right
        return table
    }()

    private enum State: Sendable {
        case idle
        /// 乾淨地按著，可能成為一下點按
        case pressing(since: TimeInterval)
        /// 雙擊的第一下已點完，等第二下
        case awaitingSecondTap(releasedAt: TimeInterval)
        /// 按住模式錄音中
        case holding(since: TimeInterval)
        /// 不乾淨的按壓、或點按已觸發：等這顆鍵放開，期間什麼都不做
        case waitingForRelease
    }

    public let role: Role
    public let binding: HotkeyBinding
    private var state: State = .idle

    public init(role: Role, binding: HotkeyBinding) {
        self.role = role
        self.binding = binding
    }

    /// flagsChanged 事件。`flags`＝`CGEventFlags.rawValue`。
    public mutating func flagsChanged(keyCode: Int64, flags: UInt64, at t: TimeInterval) -> Action? {
        guard binding.isEnabled else { return nil }
        guard keyCode == binding.key.keyCode else {
            // 別的修飾鍵按下＝其他輸入；放開不算（例如按住熱鍵前先放開的 Shift）
            if let flag = Self.modifierFlagByKeyCode[keyCode], flags & flag != 0 {
                return otherInput(at: t)
            }
            return nil
        }
        if flags & binding.key.deviceFlag != 0 {
            let clean = flags & Self.otherModifierMask & ~binding.key.deviceFlag == 0
            return keyDown(clean: clean, at: t)
        }
        return keyUp(at: t)
    }

    /// 一般按鍵按下或滑鼠按下（不含自家合成事件、點自家 HUD）
    public mutating func otherInput(at t: TimeInterval) -> Action? {
        switch state {
        case .holding(let since):
            guard t - since < Self.holdInterruptWindow else { return nil }
            state = .waitingForRelease
            return .holdCancelled(at: t)
        case .pressing:
            state = .waitingForRelease
        case .awaitingSecondTap:
            state = .idle
        case .idle, .waitingForRelease:
            break
        }
        return nil
    }

    /// event tap 被系統暫停後恢復：期間的放開事件可能漏掉。按住中一律當成放開，否則麥克風會一直開著。
    public mutating func reset(at t: TimeInterval) -> Action? {
        defer { state = .idle }
        if case .holding = state { return .holdEnded(at: t) }
        return nil
    }

    private mutating func keyDown(clean: Bool, at t: TimeInterval) -> Action? {
        switch state {
        case .pressing, .holding, .waitingForRelease:
            return nil   // 已經按著（重複的 flagsChanged），不重新開始
        case .idle, .awaitingSecondTap:
            break
        }
        guard clean else {
            state = .waitingForRelease
            return nil
        }
        if case .awaitingSecondTap(let releasedAt) = state, t - releasedAt <= Self.doubleTapMaxGap {
            switch role {
            case .hold:
                state = .holding(since: t)
                return .holdBegan(at: t)
            case .toggle:
                state = .waitingForRelease
                return .toggle(at: t)
            }
        }
        // 第一下（或雙擊間隔太久，重新算第一下）
        if role == .hold, binding.trigger == .single {
            state = .holding(since: t)
            return .holdBegan(at: t)
        }
        state = .pressing(since: t)
        return nil
    }

    private mutating func keyUp(at t: TimeInterval) -> Action? {
        switch state {
        case .holding(let since):
            state = .idle
            return t - since < Self.tapMaxDuration ? .holdCancelled(at: t) : .holdEnded(at: t)
        case .pressing(let since):
            state = .idle
            guard t - since < Self.tapMaxDuration else { return nil }
            if binding.trigger == .double {
                state = .awaitingSecondTap(releasedAt: t)
                return nil
            }
            return .toggle(at: t)   // 單擊的 pressing 只會出現在點按模式（按住模式單擊直接進 holding）
        case .waitingForRelease:
            state = .idle
            return nil
        case .idle, .awaitingSecondTap:
            return nil
        }
    }
}
