import Testing
@testable import SaymendCore

/// 熱鍵手勢辨識（設計 docs/superpowers/specs/2026-12-02-hotkey-modes-design.md §3）
@Suite struct HotkeyGestureRecognizerTests {
    typealias R = HotkeyGestureRecognizer
    static let leftShift: (code: Int64, flag: UInt64) = (56, 0x2)

    /// 依序餵事件，收集所有動作
    struct Driver {
        var r: R
        var held: UInt64 = 0
        var actions: [R.Action] = []

        init(_ role: R.Role, _ trigger: HotkeyTrigger, _ key: ModifierKey) {
            r = R(role: role, binding: HotkeyBinding(trigger: trigger, key: key))
        }

        mutating func down(_ key: ModifierKey, at t: Double) { press(code: key.keyCode, flag: key.deviceFlag, at: t) }
        mutating func up(_ key: ModifierKey, at t: Double) { release(code: key.keyCode, flag: key.deviceFlag, at: t) }
        mutating func press(code: Int64, flag: UInt64, at t: Double) {
            held |= flag
            if let a = r.flagsChanged(keyCode: code, flags: held, at: t) { actions.append(a) }
        }
        mutating func release(code: Int64, flag: UInt64, at t: Double) {
            held &= ~flag
            if let a = r.flagsChanged(keyCode: code, flags: held, at: t) { actions.append(a) }
        }
        mutating func other(at t: Double) { if let a = r.otherInput(at: t) { actions.append(a) } }
        mutating func tap(_ key: ModifierKey, at t: Double) { down(key, at: t); up(key, at: t + 0.1) }
    }

    // MARK: - 按住

    @Test func holdSingle_pressBeginsAndReleaseEnds() {
        var d = Driver(.hold, .single, .rightCommand)
        d.down(.rightCommand, at: 1)
        d.up(.rightCommand, at: 2)
        #expect(d.actions == [.holdBegan(at: 1), .holdEnded(at: 2)])
    }

    @Test func holdSingle_shortPressIsCancelled() {
        var d = Driver(.hold, .single, .leftOption)
        d.down(.leftOption, at: 1)
        d.up(.leftOption, at: 1.2)
        #expect(d.actions == [.holdBegan(at: 1), .holdCancelled(at: 1.2)])
    }

    /// 左 Cmd 當熱鍵時的 ⌘C：按下就開錄，C 一按下立刻取消，之後放開不再有動作
    @Test func holdSingle_otherKeyWhileHeldCancelsOnce() {
        var d = Driver(.hold, .single, .leftCommand)
        d.down(.leftCommand, at: 1)
        d.other(at: 1.5)
        d.up(.leftCommand, at: 3)
        #expect(d.actions == [.holdBegan(at: 1), .holdCancelled(at: 1.5)])
    }

    /// 已經按住說了一陣子才碰到別的鍵：不取消（丟掉會吃掉整段話），放開照常結束
    @Test func holdSingle_otherInputAfterInterruptWindowIsIgnored() {
        var d = Driver(.hold, .single, .leftCommand)
        d.down(.leftCommand, at: 1)
        d.other(at: 1 + R.holdInterruptWindow + 0.01)
        d.up(.leftCommand, at: 5)
        #expect(d.actions == [.holdBegan(at: 1), .holdEnded(at: 5)])
    }

    @Test func holdSingle_otherModifierPressedWhileHeldCancels() {
        var d = Driver(.hold, .single, .rightCommand)
        d.down(.rightCommand, at: 1)
        d.press(code: Self.leftShift.code, flag: Self.leftShift.flag, at: 1.5)
        #expect(d.actions == [.holdBegan(at: 1), .holdCancelled(at: 1.5)])
    }

    /// 先按著 Shift 再按熱鍵＝快捷鍵，不開錄
    @Test func holdSingle_pressWithOtherModifierHeldDoesNothing() {
        var d = Driver(.hold, .single, .rightCommand)
        d.press(code: Self.leftShift.code, flag: Self.leftShift.flag, at: 0.5)
        d.down(.rightCommand, at: 1)
        d.up(.rightCommand, at: 2)
        #expect(d.actions.isEmpty)
    }

    /// 左右判斷用 device flag：按著右 Cmd 時按放左 Cmd 不影響（通用 maskCommand 會誤判成放開）
    @Test func holdSingle_otherSideOfSameModifierIsSeparateKey() {
        var d = Driver(.hold, .single, .rightCommand)
        d.down(.rightCommand, at: 1)
        d.down(.leftCommand, at: 1.5)   // 別的修飾鍵按下＝其他輸入，取消
        #expect(d.actions == [.holdBegan(at: 1), .holdCancelled(at: 1.5)])

        var e = Driver(.hold, .single, .rightCommand)
        e.down(.leftCommand, at: 0.5)   // 先按著左 Cmd：右 Cmd 不乾淨
        e.down(.rightCommand, at: 1)
        e.up(.leftCommand, at: 1.5)
        e.up(.rightCommand, at: 2)
        #expect(e.actions.isEmpty)
    }

    @Test func holdSingle_fnKey() {
        var d = Driver(.hold, .single, .fn)
        d.down(.fn, at: 1)
        d.up(.fn, at: 2)
        #expect(d.actions == [.holdBegan(at: 1), .holdEnded(at: 2)])
    }

    @Test func holdDouble_secondPressHeldBeginsAndReleaseEnds() {
        var d = Driver(.hold, .double, .rightOption)
        d.tap(.rightOption, at: 1)          // 1.0–1.1
        d.down(.rightOption, at: 1.3)
        d.up(.rightOption, at: 3)
        #expect(d.actions == [.holdBegan(at: 1.3), .holdEnded(at: 3)])
    }

    @Test func holdDouble_singlePressDoesNothing() {
        var d = Driver(.hold, .double, .rightOption)
        d.down(.rightOption, at: 1)
        d.up(.rightOption, at: 3)
        #expect(d.actions.isEmpty)
    }

    @Test func holdDouble_gapTooLongStartsOver() {
        var d = Driver(.hold, .double, .rightOption)
        d.tap(.rightOption, at: 1)                                     // 放開於 1.1
        d.down(.rightOption, at: 1.1 + R.doubleTapMaxGap + 0.05)       // 太久：重新算第一下
        d.up(.rightOption, at: 1.6)
        d.down(.rightOption, at: 1.8)                                  // 和上一下構成雙擊
        #expect(d.actions == [.holdBegan(at: 1.8)])
    }

    @Test func holdDouble_otherInputBetweenTapsResets() {
        var d = Driver(.hold, .double, .rightOption)
        d.tap(.rightOption, at: 1)
        d.other(at: 1.15)
        d.down(.rightOption, at: 1.3)
        #expect(d.actions.isEmpty)
    }

    @Test func holdDouble_quickDoubleTapIsCancelled() {
        var d = Driver(.hold, .double, .rightOption)
        d.tap(.rightOption, at: 1)
        d.down(.rightOption, at: 1.25)
        d.up(.rightOption, at: 1.5)
        #expect(d.actions == [.holdBegan(at: 1.25), .holdCancelled(at: 1.5)])
    }

    // MARK: - 點按

    @Test func toggleSingle_firesOnCleanRelease() {
        var d = Driver(.toggle, .single, .rightCommand)
        d.down(.rightCommand, at: 1)
        #expect(d.actions.isEmpty)         // 按下時還不觸發
        d.up(.rightCommand, at: 1.1)
        d.tap(.rightCommand, at: 5)
        #expect(d.actions == [.toggle(at: 1.1), .toggle(at: 5.1)])
    }

    @Test func toggleSingle_shortcutDoesNotFire() {
        var d = Driver(.toggle, .single, .rightCommand)
        d.down(.rightCommand, at: 1)
        d.other(at: 1.05)                  // ⌘C
        d.up(.rightCommand, at: 1.1)
        #expect(d.actions.isEmpty)
    }

    @Test func toggleSingle_longPressDoesNotFire() {
        var d = Driver(.toggle, .single, .rightCommand)
        d.down(.rightCommand, at: 1)
        d.up(.rightCommand, at: 1 + R.tapMaxDuration)
        #expect(d.actions.isEmpty)
    }

    @Test func toggleDouble_firesOnSecondPressOnly() {
        var d = Driver(.toggle, .double, .leftControl)
        d.tap(.leftControl, at: 1)
        #expect(d.actions.isEmpty)
        d.down(.leftControl, at: 1.3)
        d.up(.leftControl, at: 2.5)        // 第二下按很久也一樣，放開不再有動作
        #expect(d.actions == [.toggle(at: 1.3)])
    }

    @Test func toggleDouble_thirdTapStartsANewDoubleTap() {
        var d = Driver(.toggle, .double, .leftControl)
        d.tap(.leftControl, at: 1)
        d.tap(.leftControl, at: 1.3)      // 觸發
        d.tap(.leftControl, at: 1.6)      // 新的第一下
        d.tap(.leftControl, at: 1.9)      // 觸發
        #expect(d.actions == [.toggle(at: 1.3), .toggle(at: 1.9)])
    }

    @Test func toggleDouble_dirtyFirstTapDoesNotCount() {
        var d = Driver(.toggle, .double, .leftControl)
        d.down(.leftControl, at: 1)
        d.other(at: 1.05)
        d.up(.leftControl, at: 1.1)
        d.tap(.leftControl, at: 1.3)
        #expect(d.actions.isEmpty)
    }

    // MARK: - 其他

    @Test func offBindingNeverFires() {
        var d = Driver(.hold, .off, .rightCommand)
        d.down(.rightCommand, at: 1)
        d.up(.rightCommand, at: 2)
        #expect(d.actions.isEmpty)
    }

    @Test func otherKeysAreIgnored() {
        var d = Driver(.hold, .single, .rightCommand)
        d.down(.rightOption, at: 1)
        d.up(.rightOption, at: 2)
        #expect(d.actions.isEmpty)
    }

    @Test func resetWhileHoldingEndsTheHold() {
        var r = R(role: .hold, binding: HotkeyBinding(trigger: .single, key: .rightCommand))
        _ = r.flagsChanged(keyCode: 54, flags: ModifierKey.rightCommand.deviceFlag, at: 1)
        #expect(r.reset(at: 5) == .holdEnded(at: 5))
        #expect(r.flagsChanged(keyCode: 54, flags: 0, at: 6) == nil)   // 遲到的放開不再有動作
        #expect(r.reset(at: 7) == nil)
    }

    @Test func bindingStorageRoundTrip() {
        let b = HotkeyBinding(trigger: .double, key: .leftOption)
        #expect(b.storageValue == "double:leftOption")
        #expect(HotkeyBinding(storageValue: "double:leftOption") == b)
        #expect(HotkeyBinding(storageValue: "off:fn") == HotkeyBinding(trigger: .off, key: .fn))
        #expect(HotkeyBinding(storageValue: "rightCommand") == nil)
        #expect(HotkeyBinding(storageValue: "triple:fn") == nil)
    }

    @Test func conflictDisablesToggle() {
        let hold = HotkeyBinding(trigger: .single, key: .rightCommand)
        let same = HotkeyBinding(trigger: .double, key: .rightCommand)
        #expect(HotkeyBinding.conflicts(hold: hold, toggle: same))
        #expect(HotkeyBinding.effectiveToggle(hold: hold, toggle: same).isEnabled == false)
        // 按住關閉時不衝突
        let holdOff = HotkeyBinding(trigger: .off, key: .rightCommand)
        #expect(!HotkeyBinding.conflicts(hold: holdOff, toggle: same))
        #expect(HotkeyBinding.effectiveToggle(hold: holdOff, toggle: same) == same)
        // 點按不開放 Fn
        let fnToggle = HotkeyBinding(trigger: .single, key: .fn)
        #expect(HotkeyBinding.effectiveToggle(hold: hold, toggle: fnToggle).isEnabled == false)
    }

    @Test func keyCodesAndFlags() {
        #expect(ModifierKey.allCases.map(\.keyCode) == [55, 54, 58, 61, 59, 62, 63])
        #expect(ModifierKey.toggleChoices.contains(.fn) == false)
        #expect(Set(ModifierKey.allCases.map(\.deviceFlag)).count == ModifierKey.allCases.count)
    }
}
