import Foundation
import Testing
@testable import SaymendCore

@MainActor
@Test func pressStartsHoldListening() {
    let (c, audio, asr, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    #expect(c.phase == .listening(.hold))
    #expect(audio.startCount == 1)
    #expect(asr.startCount == 1)
    #expect(hud.states.last == .listening(mode: .hold, volatile: ""))
}

@MainActor
@Test func quickTapSwitchesToLockedMode() {
    let (c, audio, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.2)          // 0.2s < 0.3s → 鎖定
    #expect(c.phase == .listening(.locked))
    #expect(audio.stopCount == 0)       // 不停止
    #expect(hud.states.last == .listening(mode: .locked, volatile: ""))
}

@MainActor
@Test func longHoldReleaseEndsListening() {
    let (c, audio, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)          // 1.0s ≥ 0.3s → 結束
    #expect(c.phase == .idle)
    #expect(audio.stopCount == 1)
}

@MainActor
@Test func secondTapEndsLockedSession() {
    let (c, audio, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)          // 進鎖定
    c.hotkeyPressed(at: 15.0)
    c.hotkeyReleased(at: 15.1)          // 第二次短按 → 結束
    #expect(c.phase == .idle)
    #expect(audio.stopCount == 1)
}

@MainActor
@Test func escapeDiscardsUtteranceAndEndsSession() {
    let ax = FakeRangeReplacer()
    let (c, audio, asr, key, _, hud) = makeController(rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("要丟掉"), at: 10.5)
    c.escapePressed()
    #expect(c.phase == .idle)
    #expect(asr.cancelCount == 1)
    #expect(audio.stopCount == 1)
    // issue #44：退回走 verified AX 範圍替換（anchor 0、expected＝鏡像、new＝""），零鍵盤事件
    #expect(ax.calls.count == 1)
    #expect(ax.calls.first?.location == 0 && ax.calls.first?.expected == "要丟掉" && ax.calls.first?.new == "")
    #expect(key.ops == [.insert("要丟掉")])
    #expect(hud.states.last == .hidden)
}

/// **issue #21 的驗收**：話語閉合（quietGap 1.5 秒）之後按 Esc，字仍然要退掉。
///
/// 這條取代了 `escapeAfterUtteranceClosedRetractsNothing`——那條釘住的是舊行為「話語閉合後 Esc 退不掉」，
/// 它的註解就寫著「日後若決定改成 Esc 退掉整個聽寫階段的文字，這條會失敗，提醒改的人那是一個有意的行為變更」。
/// 現在正是那個有意的變更：實機 2026-08-08 使用者等文字落進 Antinote 才按 Esc、字沒退（issue #16 驗收 ⑤ → #21）。
/// 機制：coordinator 的欄位鏡像含潤飾在途的 raw，Esc 以整個鏡像為 expected 做 verified AX 替換。
@MainActor
@Test func escapeAfterUtteranceClosedRetractsTheWholeSession() {
    let polisher = GatedIntentService()
    polisher.gated = true                       // 卡住潤飾：文字已閉合、潤飾在途、currentUtteranceText 為空
    let ax = FakeRangeReplacer()
    let (c, _, _, key, _, _) = makeController(polisher: polisher, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("已經落地的字"), at: 10.5)
    #expect(key.ops == [.insert("已經落地的字")])
    c.tick(at: 12.1)                            // 靜音 1.6 秒 > quietGap 1.5 → 話語閉合：currentUtteranceText 已歸零
    c.escapePressed()
    #expect(ax.calls.count == 1)
    #expect(ax.calls.first?.expected == "已經落地的字" && ax.calls.first?.new == "")
    #expect(key.ops == [.insert("已經落地的字")], "零鍵盤事件")
}

/// issue #38 ①：全 repo 每一條落地路徑都有 `guard !ledger.frozen`（handleTranscript／applyNewContent／
/// applyCorrection／performUndo），只有 Esc 沒有。凍結的成因是使用者剛手動編輯過欄位——
/// 這時尾端已經不是我們以為的樣子，照 `currentUtteranceText.count` 盲退格會吃掉使用者的字。
/// Esc 的另一半語意「結束聽寫」不受影響：照常停錄音、封存、回 idle。
@MainActor
@Test func escapeWhileFrozenKeepsFieldButStillEndsSession() {
    let history = FakeHistory()
    let ax = FakeRangeReplacer()
    let (c, audio, asr, key, _, hud) = makeController(rangeReplacer: ax, history: history)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("要丟掉"), at: 10.5)
    c.userActivityDetected(at: 10.8)               // 使用者手動打字 → 凍結
    #expect(c.ledger.frozen)
    key.ops.removeAll()
    c.escapePressed()
    #expect(key.ops.isEmpty && ax.calls.isEmpty, "凍結後 Esc 不得對欄位做任何寫入；實際：\(key.ops) \(ax.calls.count)")
    #expect(c.phase == .idle)
    #expect(asr.cancelCount == 1)
    #expect(audio.stopCount == 1)
    // notice 必須在 archiveSession 發出的 .hidden 之後，否則被蓋掉（同 abortForSecureField 的順序）
    #expect(hud.states.last == .notice("已凍結，未退回文字"))
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.count == 1)
    #expect(skipped.first?.outcomeText == "frozen")
    #expect(skipped.first?.utteranceRaw == "要丟掉")
}

/// issue #44：沒有 verified AX（這裡：App 不支援 AX 範圍能力）→ Esc 一個字都不動、只提示（裁定 3：不碰剪貼簿），
/// 仍照常結束聽寫。取代 #39 的 `escapeReportsWhenRetractionFails`——那條測的是退格拋錯，退格已不存在。
@MainActor
@Test func escapeWithoutVerifiedAXKeepsFieldAndNotifies() {
    let history = FakeHistory()
    let clipboard = ClipboardSpy()
    let (c, _, _, key, _, hud) = makeController(rangeReplacer: nil, clipboard: clipboard, history: history)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("要丟掉"), at: 10.5)
    c.escapePressed()
    #expect(c.phase == .idle)                                   // 仍然結束聽寫
    #expect(key.ops == [.insert("要丟掉")])                      // 純追加照常、退回零寫入
    #expect(hud.states.last == .notice(DictationController.retractionUnverifiedNotice))
    #expect(clipboard.texts.isEmpty, "按 Esc 就是要丟掉它，不進剪貼簿")
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.count == 1)
    #expect(skipped.first?.outcomeText == "unverified")
    #expect(skipped.first?.utteranceRaw == "要丟掉")
}

/// identity 或內容不符（焦點已到別的欄位、欄位被外力改動）：同樣一個字不動、只提示，但事件分類不同。
@MainActor
@Test func escapeWithFieldMismatchKeepsFieldAndNotifies() {
    let history = FakeHistory()
    let ax = FakeRangeReplacer(); ax.verifyResult = .mismatch
    let (c, _, _, key, _, hud) = makeController(rangeReplacer: ax, history: history)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("要丟掉"), at: 10.5)
    c.escapePressed()
    #expect(c.phase == .idle)
    #expect(ax.calls.isEmpty && key.ops == [.insert("要丟掉")])
    #expect(hud.states.last == .notice(DictationController.retractionUnverifiedNotice))
    #expect(history.exchanges.filter { $0.outcomeKind == "insertSkipped" }.first?.outcomeText == "fieldMismatch")
}

/// 凍結時若本 session 什麼都還沒寫進欄位，Esc 沒有東西可退，就不該發「未退回文字」的 notice、也不該記
/// insertSkipped——那會對一個不存在的操作報告失敗。（issue #44 前這條的情境是「話語已閉合」；現在閉合的話語
/// 仍在鏡像裡、仍是可退的，所以改成「連第一個字都還沒落地」。）
@MainActor
@Test func escapeWhileFrozenWithNothingToRetractStaysQuiet() {
    let history = FakeHistory()
    let (c, _, _, key, _, hud) = makeController(history: history)
    c.hotkeyPressed(at: 10.0)
    c.userActivityDetected(at: 10.3)            // 還沒有任何 finalized 就手動打字 → 凍結
    #expect(c.ledger.frozen)
    c.escapePressed()
    #expect(key.ops.isEmpty)
    #expect(c.phase == .idle)
    #expect(hud.states.last == .hidden, "沒有東西可退就不該報「未退回」；實際：\(hud.states.last.map { "\($0)" } ?? "nil")")
    #expect(history.exchanges.filter { $0.outcomeKind == "insertSkipped" }.isEmpty)
}

/// 凍結時話語已閉合（currentUtteranceText 為空）但字仍在欄位上：Esc 仍要提示「未退回」——
/// 判斷依據是整段鏡像有沒有東西可退，不是當前話語。
@MainActor
@Test func escapeWhileFrozenAfterUtteranceClosedStillReportsRetainedText() {
    let polisher = GatedIntentService()
    polisher.gated = true
    let history = FakeHistory()
    let (c, _, _, _, _, hud) = makeController(polisher: polisher, history: history)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("已經落地的字"), at: 10.5)
    c.tick(at: 12.1)                            // 話語閉合、潤飾在途
    c.userActivityDetected(at: 12.5)            // 凍結
    c.escapePressed()
    #expect(hud.states.last == .notice("已凍結，未退回文字"))
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.first?.outcomeText == "frozen")
    #expect(skipped.first?.utteranceRaw == "已經落地的字", "記的是整段鏡像，不是空的當前話語")
}

/// 潤飾落地時 AX 校驗不符（欄位被外力改動或焦點已到別的元素）：raw 同步進帳本、凍結、提示——之後沒有可信的位置可改寫。
@MainActor
@Test func polishFieldMismatchSynchronizesLedgerAndFreezes() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("你好。")
    let ax = FakeRangeReplacer(); ax.verifyResult = .mismatch
    let history = FakeHistory()
    let (c, _, _, key, _, hud) = makeController(polisher: polisher, rangeReplacer: ax, history: history)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("呃你好"), at: 11.0)
    c.tick(at: 12.6); await c.lastIntentTask?.value
    #expect(ax.calls.isEmpty && key.ops == [.insert("呃你好")])
    #expect(c.ledger.frozen)
    #expect(c.ledger.sessionText == "呃你好", "raw 已在欄位上，帳本要鏡像它")
    #expect(!c.ledger.canUndo, "什麼都沒改寫，不建版本")
    #expect(hud.states.contains(.notice("欄位已被外部改動，本段停止修正")))
    #expect(history.exchanges.filter { $0.outcomeKind == "insertSkipped" }.first?.outcomeText == "fieldMismatch")
}

/// 審查（#44）抓到：Esc 退回成功後 ledger.sessionText 沒同步，archiveSession 會把使用者剛丟掉的文字當 finalText 寫進 History。
@MainActor
@Test func escapeRetractionSyncsLedgerSoHistoryFinalTextIsEmpty() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("哈囉。")
    let history = FakeHistory()
    let (c, _, _, _, _, _) = makeController(polisher: polisher, history: history)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("哈囉"), at: 11.0)
    c.tick(at: 12.6); await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "哈囉。")
    c.escapePressed()
    #expect(history.finished.last?.finalText == nil, "已退回的文字不得成為該次聽寫的最終文字；實際：\(history.finished.last?.finalText ?? "nil")")
}

/// 審查（#44）抓到：語音「復原」作為第一句（沒有步驟可回）時，退指令話語遇 AX 校驗不符也要凍結——
/// 與其他每個 fieldMismatch 出口一致；只有 .unverified／.tailAdvanced 是「留著、鏡像它、不凍結」。
@MainActor
@Test func voiceUndoWithNothingToUndoFreezesOnFieldMismatch() async {
    let intent = GatedIntentService()
    intent.outcome = .undo
    let ax = FakeRangeReplacer(); ax.verifyResult = .mismatch
    let history = FakeHistory()
    let (c, _, _, _, _, hud) = makeController(polisher: intent, rangeReplacer: ax, history: history)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("復原"), at: 11.0)          // 第一句就是 undo：ledger 沒有版本
    c.tick(at: 12.6); await c.lastIntentTask?.value
    #expect(c.ledger.frozen)
    #expect(hud.states.contains(.notice("欄位已被外部改動，本段停止修正")))
    #expect(!hud.states.contains(.notice("沒有可復原的步驟")))
    #expect(history.exchanges.filter { $0.outcomeKind == "insertSkipped" }.first?.outcomeText == "fieldMismatch")
    // 指令話語退不掉、仍在畫面上 → 帳本要鏡像它（issue #40）。這條出口的 synchronizeObservedTail
    // 本來就寫對了，但先前無人斷言：刪掉那三行全套也不會紅。
    #expect(c.ledger.sessionText == "復原")
}

/// 同一情境、無 AX：指令話語留著、鏡像它、不凍結、提示沒有步驟。
@MainActor
@Test func voiceUndoWithNothingToUndoWithoutAXKeepsCommandAndDoesNotFreeze() async {
    let intent = GatedIntentService()
    intent.outcome = .undo
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: nil)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("復原"), at: 11.0)
    c.tick(at: 12.6); await c.lastIntentTask?.value
    #expect(!c.ledger.frozen)
    #expect(key.ops == [.insert("復原")])
    #expect(c.ledger.sessionText == "復原", "退不掉的指令話語要進鏡像")
    #expect(!c.ledger.canUndo, "不建版本")
    #expect(hud.states.contains(.notice("沒有可復原的步驟")))
}

// MARK: - issue #43：session 起始欄位 identity 的 pin／release

/// reader 在熱鍵按下的 snapshot 裡給出 identity token，controller 必須把它存進 ledger（與 axAnchor 同住）。
@MainActor
@Test func sessionPinsFieldIdentityFromReaderSnapshot() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 5, fieldIdentity: FieldIdentity(token: 7))
    let (c, _, _, _, _, _) = makeController(fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    #expect(c.ledger.fieldIdentity == FieldIdentity(token: 7))
    #expect(c.ledger.axAnchor == 5)
}

/// 選取即目標走的是另一個 begin 呼叫點，identity 一樣要進 ledger。
@MainActor
@Test func selectionSessionPinsFieldIdentityToo() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 3,
                                  fieldIdentity: FieldIdentity(token: 9),
                                  selectedRange: .init(location: 3, length: 4), selectedText: "選取文字")
    let (c, _, _, _, _, _) = makeController(fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    #expect(c.ledger.fieldIdentity == FieldIdentity(token: 9))
    #expect(c.ledger.axAnchor == 3)
}

/// archive 時把 begin 拿到的 token 歸還給 reader（registry 引用計數減一），ledger 清空。
@MainActor
@Test func archiveReleasesThePinnedFieldIdentity() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 7))
    let (c, _, _, _, _, _) = makeController(fieldReader: reader)
    c.hotkeyPressed(at: 10.0)                               // snapshot #1：採用
    #expect(reader.released.isEmpty)
    // issue #37 起每句 finalized 有**兩道**閘門查詢：controller 的密碼守衛（snapshot #2）、
    // coordinator 寫入前的那道（snapshot #3）。FakeFieldReader 走 protocol 預設實作＝各一次
    // snapshot ＋ 各當場歸還，所以這裡是兩筆而非一筆。
    c.handleTranscript(.finalized("字"), at: 10.5)
    #expect(reader.released == [FieldIdentity(token: 7), FieldIdentity(token: 7)],
            "兩道閘門的 snapshot 都不採用，都要立即歸還")
    #expect(c.ledger.fieldIdentity == FieldIdentity(token: 7), "ledger 那一份不受影響")
    c.escapePressed()                                       // → archiveSession：歸還採用的那一份
    #expect(reader.released == [FieldIdentity(token: 7), FieldIdentity(token: 7), FieldIdentity(token: 7)])
    #expect(reader.released.count == reader.snapshots, "不變式：每個 snapshot 的 token 最終都歸還恰一次")
    #expect(c.ledger.fieldIdentity == nil)
}

/// 開始時就在密碼欄位：不開 session，snapshot 的 token 也不得洩漏。
@MainActor
@Test func secureFieldAtStartReleasesTheSnapshotToken() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: true, fieldIdentity: FieldIdentity(token: 7))
    let (c, _, _, _, _, _) = makeController(fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    #expect(!c.ledger.isActive)
    #expect(reader.released == [FieldIdentity(token: 7)])
    #expect(reader.released.count == reader.snapshots)
}

/// reader 沒給 identity（無 AX）：沒東西可歸還，controller 不得對 reader 呼叫 release(nil) 製造噪音。
@MainActor
@Test func sessionWithoutIdentityArchivesCleanly() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: nil)
    let (c, _, _, _, _, _) = makeController(fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("字"), at: 10.5)
    #expect(c.ledger.fieldIdentity == nil)
    c.escapePressed()
    #expect(reader.released.isEmpty)
}

/// 延續窗內再按熱鍵＝同 session（規格 §3.4），不走 begin：identity 維持起始那一個、不歸還。
/// 即使 reader 此刻回報另一個 token（焦點已移）也不改——「resume 要不要重新驗證欄位」是 #44 的事，
/// 本票只釘住現況：session 期間 ledger 的 identity 只在 begin 設一次、archive 清一次。
@MainActor
@Test func lingerResumeKeepsPinnedIdentityWithoutReleasing() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("你好。")
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 7))
    let (c, _, asr, _, _, _) = makeController(polisher: polisher, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("呃你好"), at: 10.5)
    c.hotkeyReleased(at: 11.0)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)
    await c.lastIntentTask?.value
    #expect(c.isLingering)
    let releasedBeforeResume = reader.released.count        // 前面每句 finalized 的守衛 snapshot 都已當場歸還
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 8))
    c.hotkeyPressed(at: 12.0)                               // 延續窗內再按 → resume：不 begin，新 token 當場歸還
    #expect(c.ledger.fieldIdentity == FieldIdentity(token: 7))
    #expect(reader.released.suffix(1) == [FieldIdentity(token: 8)])
    #expect(reader.released.count == releasedBeforeResume + 1)
    c.escapePressed()
    #expect(reader.released.last == FieldIdentity(token: 7), "最後歸還的是起始採用的那一個")
    #expect(reader.released.count == reader.snapshots, "不變式：每個 snapshot 的 token 最終都歸還恰一次")
}

@MainActor
@Test func pressWhileHoldIsIgnored() {
    let (c, audio, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyPressed(at: 10.05)          // key repeat
    #expect(audio.startCount == 1)
}

@MainActor
@Test func finalizedInsertsAndVolatileGoesToHUD() {
    let (c, _, _, key, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.volatile("你"), at: 10.5)
    c.handleTranscript(.finalized("你好"), at: 11.0)
    #expect(hud.states.contains(.listening(mode: .hold, volatile: "你")))
    #expect(key.ops == [.insert("你好")])
}

@MainActor
@Test func quietGapPolishesAndReplacesTail() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("你好。")
    let ax = FakeRangeReplacer()
    let (c, _, _, key, _, _) = makeController(polisher: polisher, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                    // 鎖定
    c.handleTranscript(.finalized("呃你好"), at: 11.0)
    c.tick(at: 12.6)                              // 1.6s quiet → 潤飾
    await c.lastIntentTask?.value
    #expect(polisher.calls.map(\.raw) == ["呃你好"])
    #expect(key.ops == [.insert("呃你好")])                               // 潤飾不再退格重打（issue #44）
    #expect(ax.calls.count == 1)
    #expect(ax.calls.first?.location == 0 && ax.calls.first?.expected == "呃你好" && ax.calls.first?.new == "你好。")
}

@MainActor
@Test func replaceAbortsWhenNextUtteranceStarted() async {
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let (c, _, _, key, _, hud) = makeController(polisher: polisher, fieldReader: FakeFieldReader())   // 無 anchor → 回收不可用
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)                              // 潤飾發出（被 gate 卡住）
    c.handleTranscript(.finalized("第二段"), at: 13.0)  // 尾端前進
    polisher.release()
    await c.lastIntentTask?.value
    #expect(key.ops == [.insert("第一段"), .insert("第二段")])   // 不得替換
    // 成因要說得出口：這是「尾端已前進」，不是凍結、也不是寫入失敗（M10-C #5）
    #expect(hud.states.contains(.notice(insertSkipNotice(.tailAdvanced))))
}

// MARK: - 回收晚到的潤飾（M10-C #7）

@MainActor
@Test func lateArrivingPolishIsRecoveredInPlace() async {
    // 連續講話的主場景：第一句還在潤飾，第二句已經落地 → 尾端前進。
    // 過去這裡直接放棄潤飾、螢幕留原始轉錄；現在改以絕對範圍就地回收。
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let ax = FakeRangeReplacer()
    let field = FakeFieldReader()
    field.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))
    let history = FakeHistory()
    let (c, _, _, key, _, hud) = makeController(polisher: polisher, rangeReplacer: ax,
                                                fieldReader: field, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)                                    // 第一段的潤飾發出（被 gate 卡住）
    c.handleTranscript(.finalized("第二段"), at: 13.0)    // 尾端前進
    polisher.release()
    await c.lastIntentTask?.value

    // 位置＝session 錨點 + 已定稿文字長度（此時尚無定稿，故為 0）
    #expect(ax.preservingCaretCalls.count == 1)
    #expect(ax.preservingCaretCalls.first?.location == 0)
    #expect(ax.preservingCaretCalls.first?.expected == "第一段")
    #expect(ax.preservingCaretCalls.first?.new == "第一段。")
    #expect(key.ops == [.insert("第一段"), .insert("第二段")])   // 第二段一個字都不能被動到
    #expect(ax.calls.isEmpty)                            // 不走會把游標收到中段的尾端路徑
    #expect(!hud.states.contains(.notice(insertSkipNotice(.tailAdvanced))))
    #expect(history.exchanges.contains { $0.outcomeKind == "insertRecovered" })
    #expect(history.exchanges.contains { $0.outcomeText?.contains("第一段。") == true })
    #expect(c.ledger.sessionText == "第一段。")            // 帳本收的是潤飾後的版本
}

@MainActor
@Test func recoveredLocationCountsAnchorPlusCommittedText() async {
    // 位置公式的兩個項都要有牙：錨點刻意非 0，且回收的那句前面已經有一句定稿文字。
    // （若錨點是 0、前面又沒有定稿，location 會剛好等於 0，公式被拿掉也測不出來。）
    let polisher = GatedIntentService()
    polisher.outcomeByRaw = ["第一段": .newContent("第一段。"), "第二段": .newContent("第二段。")]
    polisher.gatedRaws = ["第二段"]                       // 只卡第二句
    let ax = FakeRangeReplacer()
    let field = FakeFieldReader()
    field.context = FieldContext(hasFocusedElement: true, caretLocation: 100, fieldIdentity: FieldIdentity(token: 1))
    let (c, _, _, _, _, _) = makeController(polisher: polisher, rangeReplacer: ax, fieldReader: field)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value                        // 第一段正常落地 → 帳本 = "第一段。"（4 個 UTF-16）
    #expect(c.ledger.sessionText == "第一段。")

    c.handleTranscript(.finalized("第二段"), at: 13.0)
    c.tick(at: 14.6)                                     // 第二段的潤飾發出（被 gate 卡住）
    c.handleTranscript(.finalized("第三段"), at: 15.0)     // 尾端前進
    polisher.release()
    await c.lastIntentTask?.value

    #expect(ax.preservingCaretCalls.count == 1)
    #expect(ax.preservingCaretCalls.first?.location == 104)   // 100（錨點）+ 4（已定稿）
    #expect(ax.preservingCaretCalls.first?.expected == "第二段")
    #expect(c.ledger.sessionText == "第一段。第二段。")
}

@MainActor
@Test func recoveryUsesLiveLedgerNotTheSnapshotTimeSessionText() async {
    // 這條鎖住整個設計的承重不變式：位置必須用「套用當下」的 ledger.sessionText，
    // 不能用 processUtterance 當下捕捉的 sessionBefore。
    //
    // 讓兩者真的分岔的時序：第一句還在潤飾（gated）時，第二句就閉合了自己的 utterance
    // 邊界——此刻 sessionBefore 還是空的。之後第一句才落地，第二句的位置就得算進它。
    // 若改用 sessionBefore，第二句會回到 anchor+0，覆蓋掉第一句的文字。
    let polisher = GatedIntentService()
    polisher.outcomeByRaw = ["第一段": .newContent("第一段。"), "第二段": .newContent("第二段。")]
    polisher.gatedRaws = ["第一段"]                       // 只卡第一句
    let ax = FakeRangeReplacer()
    let field = FakeFieldReader()
    field.context = FieldContext(hasFocusedElement: true, caretLocation: 100, fieldIdentity: FieldIdentity(token: 1))
    let (c, _, _, _, _, _) = makeController(polisher: polisher, rangeReplacer: ax, fieldReader: field)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)                                     // 第一句派發，卡住
    c.handleTranscript(.finalized("第二段"), at: 13.0)
    c.tick(at: 14.6)                                     // 第二句閉合：此刻 sessionBefore 仍是空字串
    c.handleTranscript(.finalized("第三段"), at: 15.0)     // 尾端再前進，讓第二句也回收不了快路徑
    polisher.release()
    await c.lastIntentTask?.value

    #expect(ax.preservingCaretCalls.count == 2)
    // 第一句：錨點 + 0（前面沒有已定稿文字）
    #expect(ax.preservingCaretCalls.first?.location == 100)
    #expect(ax.preservingCaretCalls.first?.expected == "第一段")
    // 第二句：錨點 + 4（「第一段。」已定稿）。用 sessionBefore 的話這裡會是 100，直接覆蓋掉第一句。
    #expect(ax.preservingCaretCalls.last?.location == 104)
    #expect(ax.preservingCaretCalls.last?.expected == "第二段")
    #expect(c.ledger.sessionText == "第一段。第二段。")
}

@MainActor
@Test func recoveryLocationCountsUTF16UnitsNotCharacters() async {
    // AX 的 offset 是 UTF-16 單位。純中文字每字剛好 1 個單位，兩種算法數值相同、
    // 測不出差別；代理對（emoji）才會分岔——「第一段😀」是 4 個 Character、5 個 UTF-16 單位。
    let polisher = GatedIntentService()
    polisher.outcomeByRaw = ["第一段": .newContent("第一段😀"), "第二段": .newContent("第二段。")]
    polisher.gatedRaws = ["第一段"]
    let ax = FakeRangeReplacer()
    let field = FakeFieldReader()
    field.context = FieldContext(hasFocusedElement: true, caretLocation: 100, fieldIdentity: FieldIdentity(token: 1))
    let (c, _, _, _, _, _) = makeController(polisher: polisher, rangeReplacer: ax, fieldReader: field)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二段"), at: 13.0)
    c.tick(at: 14.6)
    c.handleTranscript(.finalized("第三段"), at: 15.0)
    polisher.release()
    await c.lastIntentTask?.value

    #expect(ax.preservingCaretCalls.count == 2)
    #expect(ax.preservingCaretCalls.last?.location == 105)   // 100 + 5（用 .count 會算成 104）
}

@MainActor
@Test func recoveryHighlightDoesNotFrameTheUntouchedNextUtterance() async {
    // 回收成功時，畫面上已經有下一句的原文。舊文鏡像若漏掉它，diff 會把使用者
    // 還沒被碰的那句也框進「剛改動」——M10-C 的主場景每次都會踩到。
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let ax = FakeRangeReplacer()
    let field = FakeFieldReader()
    field.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))
    let feedback = FakeFeedback()
    let (c, _, _, _, _, _) = makeController(polisher: polisher, rangeReplacer: ax,
                                            fieldReader: field, feedback: feedback)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二段"), at: 13.0)
    polisher.release()
    await c.lastIntentTask?.value

    // 舊文＝「第一段第二段」、新文＝「第一段。第二段」，異動只有中間新增的「。」
    let updates: [FeedbackUpdate] = feedback.events.compactMap {
        if case .updated(let u) = $0 { return u }; return nil
    }
    let withHighlight = updates.last { $0.highlight != nil }
    #expect(withHighlight?.oldText == "第一段第二段")
    #expect(withHighlight?.text == "第一段。第二段")
    // 高亮長度只能是那一個字元（2 UTF-16 單位以內），不能把「第二段」整段吃進去
    #expect((withHighlight?.highlight?.length ?? 99) <= 2)
}

@MainActor
@Test func lateArrivingPolishKeepsRawWhenFieldChangedUnderneath() async {
    // 潤飾在途時使用者手動改了那一句 → 校驗不符 → 放棄回收，原文與使用者的修改都留著
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let ax = FakeRangeReplacer()
    ax.verifyResult = .mismatch
    let field = FakeFieldReader()
    field.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))
    let history = FakeHistory()
    let (c, _, _, _, _, hud) = makeController(polisher: polisher, rangeReplacer: ax,
                                              fieldReader: field, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二段"), at: 13.0)
    polisher.release()
    await c.lastIntentTask?.value

    #expect(ax.preservingCaretCalls.isEmpty)            // 校驗不過＝一個字都不准寫
    #expect(hud.states.contains(.notice(insertSkipNotice(.tailAdvanced))))
    #expect(history.exchanges.contains { $0.outcomeText == "counterMismatch" })
    #expect(!history.exchanges.contains { $0.outcomeKind == "insertRecovered" })
}

@MainActor
@Test func lateArrivingPolishKeepsRawWithoutAXCapability() async {
    // 無 AX 範圍能力的 App：維持現狀保留原文，但要說得出原因（不做退格重打，見 spec §2.2）
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let (c, _, _, key, _, hud) = makeController(polisher: polisher, rangeReplacer: nil)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二段"), at: 13.0)
    polisher.release()
    await c.lastIntentTask?.value

    #expect(key.ops == [.insert("第一段"), .insert("第二段")])
    #expect(hud.states.contains(.notice(insertSkipNotice(.tailAdvanced))))
}

@MainActor
@Test func frozenMidPolishReportsItsOwnCause() async {
    // 凍結發生在「潤飾已派發、尚未回來」的窗口內，才會走到 applyNewContent 的凍結守衛。
    // （凍結早於派發時走的是別條路——finalized 的剪貼簿急救。）
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("你好。")
    let (c, _, _, key, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("呃你好"), at: 11.0)
    c.tick(at: 12.6)                          // 潤飾發出（被 gate 卡住）
    c.userActivityDetected(at: 12.8)          // 在途時使用者手動打字 → 凍結
    polisher.release()
    await c.lastIntentTask?.value
    #expect(key.ops == [.insert("呃你好")])    // 凍結後不得改寫欄位
    // 成因要說得出口，且不得與「尾端已前進」共用同一句（M10-C #5）
    #expect(hud.states.contains(.notice(insertSkipNotice(.frozen))))
    #expect(!hud.states.contains(.notice(insertSkipNotice(.tailAdvanced))))
}

@MainActor
@Test func degradedKeepsRawAndNotifies() async {
    let polisher = GatedIntentService()
    polisher.outcome = .degraded(reason: "測試")
    let (c, _, _, key, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("原文"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(key.ops == [.insert("原文")])          // 原文保留，無退格
    #expect(hud.states.contains(.notice("未潤飾（測試）")))
}

@MainActor
@Test func fallbackPathTailKeepsRaw() async {
    let polisher = GatedIntentService()
    polisher.outcome = .degraded(reason: "測試降級")
    let clip = ClipboardSpy()
    let (c, _, _, key, _, hud) = makeController(polisher: polisher, clipboard: clip)

    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("原文"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value

    // 1. 欄位：raw 保留、無退格、無 LLM 文字落地
    #expect(key.ops == [.insert("原文")])
    // 2. ledger 鏡像已同步
    #expect(c.ledger.sessionText == "原文")
    // 3. 不建立 undo 版本（空 session 首句 degraded → 仍不可 undo）
    #expect(c.ledger.canUndo == false)
    // 4. tail 不碰剪貼簿
    #expect(clip.texts.isEmpty)
    // 5. HUD 提示
    #expect(hud.states.contains(.notice("未潤飾（測試降級）")))
}

@MainActor
@Test(arguments: [false, true]) func fallbackPathSelectionPutsCommandRawInClipboard(earlierRescueInClipboard: Bool) async {
    // selection degraded：既有行為（clipboardRescue(commandRaw)），本 task 驗證未被破壞
    let polisher = GatedIntentService()
    polisher.outcome = .degraded(reason: "測試降級")
    let clip = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let reader = FakeFieldReader()
    reader.context = selectionField("既有選取", location: 0)
    let (c, _, _, _, _, hud) = makeController(polisher: polisher, clipboard: clip, fieldReader: reader)

    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value

    #expect(clip.texts == ["改正式一點"])          // 指令話語進剪貼簿
    #expect(hud.states.contains(where: { if case .notice(let s) = $0 { return s.contains("轉錄已入剪貼簿") }; return false }))
    #expect(hud.rescueNotices == [rescueNotice("未替換（測試降級），轉錄已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
}

@MainActor
@Test func streamEndFlushesRemainderThroughPolish() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("尾巴。")
    let ax = FakeRangeReplacer()
    let (c, _, asr, key, _, _) = makeController(polisher: polisher, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("尾巴"), at: 11.0)
    c.hotkeyReleased(at: 12.0)                    // 長按結束 → audio.stop
    asr.continuation?.finish()                     // 模擬 ASR 排空後結束
    c.asrStreamEnded(at: 12.1)
    await c.lastIntentTask?.value
    #expect(polisher.calls.map(\.raw) == ["尾巴"])
    #expect(key.ops == [.insert("尾巴")])
    #expect(ax.calls.first?.expected == "尾巴" && ax.calls.first?.new == "尾巴。")
}

@MainActor
@Test func lockedSilenceTimeoutEndsSession() {
    let (c, audio, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                    // 鎖定
    c.tick(at: 75.0)                              // 60s 無活動
    #expect(c.phase == .idle)
    #expect(audio.stopCount == 1)
}

// MARK: - 排空（drain）與跨 session 隔離

/// Finding #1：結束聽寫後，ASR 排空階段的尾端 finalized 仍須上屏＋進 flush 緩衝，不能白說話。
@MainActor
@Test func drainFinalizedAfterEndIsInsertedAndFlushed() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("你好世界。")
    let ax = FakeRangeReplacer()
    let (c, _, _, key, _, _) = makeController(polisher: polisher, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("你好"), at: 10.5)
    c.hotkeyReleased(at: 11.0)                         // 長按放開 → endListening → 進排空窗
    c.handleTranscript(.finalized("世界"), at: 11.1)    // drain 尾端 finalized：仍須上屏＋入 buffer
    c.asrStreamEnded(at: 11.2)                         // 排空結束 → flush → 潤飾整句
    await c.lastIntentTask?.value
    #expect(polisher.calls.map(\.raw) == ["你好世界"])              // 尾巴「世界」沒被丟
    #expect(key.ops == [.insert("你好"), .insert("世界")])
    #expect(ax.calls.first?.expected == "你好世界" && ax.calls.first?.new == "你好世界。")
}

/// Finding #2：舊 session 的殘留 transcript 不得注入正在使用的新 session。
@MainActor
@Test func staleSessionTranscriptIsFiltered() {
    let (c, _, _, key, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)                                        // session A
    let a = c.sessionID
    c.receiveTranscript(.finalized("甲"), session: a, at: 10.5)      // 當前 session → 上屏
    #expect(key.ops.contains(.insert("甲")))
    c.hotkeyReleased(at: 11.0)                                       // 進排空窗
    c.escapePressed()                                                // 中止排空（A 的串流可能還有在途事件）
    c.hotkeyPressed(at: 12.0)                                        // 開 session B（跳號＋reset）
    let b = c.sessionID
    #expect(b != a)
    c.receiveTranscript(.finalized("污染"), session: a, at: 12.5)     // A 的殘留 → 必須丟棄
    #expect(!key.ops.contains(.insert("污染")))
    c.receiveTranscript(.finalized("乙"), session: b, at: 12.6)       // B 的正常事件 → 上屏
    #expect(key.ops.contains(.insert("乙")))
}

/// Finding #2：舊 session 的 stream-end 不得提早 flush／潤飾新 session 的半句。
@MainActor
@Test func staleStreamEndDoesNotFlushNewSession() async {
    let polisher = GatedIntentService()
    let (c, _, _, _, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)                                        // session A
    let a = c.sessionID
    c.hotkeyReleased(at: 11.0)                                       // 進排空窗
    c.escapePressed()                                                // 中止排空（A 的 stream-end 仍可能遲到）
    c.hotkeyPressed(at: 12.0)                                        // 開 session B
    c.receiveTranscript(.finalized("半句"), session: c.sessionID, at: 12.5)  // B 的半句進 buffer
    c.receiveStreamEnd(session: a, at: 12.6)                         // A 的 stale stream-end → 忽略
    await c.lastIntentTask?.value
    #expect(polisher.calls.isEmpty)                                  // 未被提早切斷潤飾
}

@MainActor
@Test func escapeSkipsPendingFlush() async {
    let polisher = GatedIntentService()
    let (c, _, asr, _, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("別潤飾我"), at: 10.5)
    c.escapePressed()
    asr.continuation?.finish()
    c.asrStreamEnded(at: 10.6)
    #expect(polisher.calls.isEmpty)               // Esc 後不得潤飾
}

// MARK: - session 生命週期 v2（lingering／凍結／帳本）

@MainActor
@Test func normalEndEntersLingeringThenArchivesAt8s() {
    let (c, _, asr, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)            // 長按結束 → finishing
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)
    #expect(c.phase == .idle)             // 對外形狀不變
    #expect(c.isLingering)
    #expect(hud.states.contains(.lingering))
    c.tick(at: 19.1)                      // 11.2 + 8 = 19.2 未到
    #expect(c.isLingering)
    c.tick(at: 19.3)
    #expect(!c.isLingering)
    #expect(hud.states.last == .hidden)
}

@MainActor
@Test func pressDuringLingerResumesSameSessionLedger() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("你好。")
    let (c, _, asr, _, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("呃你好"), at: 10.5)
    c.hotkeyReleased(at: 11.0)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)            // flush → 潤飾
    await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "你好。")
    #expect(c.isLingering)
    c.hotkeyPressed(at: 12.0)             // 延續窗內再按 → 同 session（規格 §3.4）
    #expect(c.phase == .listening(.hold))
    #expect(c.ledger.sessionText == "你好。")
    #expect(c.ledger.isActive)
}

@MainActor
@Test func escapeArchivesImmediatelyNoLinger() {
    let (c, _, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("丟"), at: 10.5)
    c.escapePressed()
    #expect(!c.isLingering)
    #expect(!c.ledger.isActive)
}

@MainActor
@Test func escapeDuringLingerArchives() {
    let (c, _, asr, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)
    #expect(c.isLingering)
    c.escapePressed()                       // 延續窗中按 Esc＝提前定稿
    #expect(!c.isLingering)
    #expect(!c.ledger.isActive)
    #expect(hud.states.last == .hidden)
}

@MainActor
@Test func lockedTimeoutArchivesAfterDrain() {
    let (c, audio, asr, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)            // 鎖定
    c.tick(at: 75.0)                      // 60 秒靜音逾時 → 排空
    #expect(audio.stopCount == 1)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 75.2)
    #expect(!c.isLingering)               // 逾時＝凍結觸發器，不進延續窗
    #expect(!c.ledger.isActive)
}

@MainActor
@Test func userActivityWhileListeningFreezesAndBlocksReplace() async {
    let polisher = GatedIntentService()
    polisher.outcome = .newContent("你好。")
    let ax = FakeRangeReplacer()
    let (c, _, asr, key, _, hud) = makeController(polisher: polisher, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("呃你好"), at: 10.5)
    c.userActivityDetected(at: 10.8)      // 使用者手動打字（設計裁決 2）
    #expect(c.ledger.frozen)
    #expect(hud.states.contains(.notice("偵測到手動輸入，本段不再修正")))
    #expect(hud.rescueNotices.isEmpty, "#61 反向守衛：凍結通知不是救援提示（內容沒進剪貼簿）")
    c.hotkeyReleased(at: 11.5)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.6)
    await c.lastIntentTask?.value
    #expect(ax.calls.isEmpty && key.ops == [.insert("呃你好")])   // 凍結後不得改寫欄位
    #expect(!c.isLingering)                  // 凍結 session 不進延續窗
    #expect(!c.ledger.isActive)
}

@MainActor
@Test func userActivityDuringLingerArchives() {
    let (c, _, asr, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)
    #expect(c.isLingering)
    c.userActivityDetected(at: 12.0)
    #expect(!c.isLingering)
    #expect(!c.ledger.isActive)
    #expect(hud.states.last == .hidden)
}

@MainActor
@Test func commitsAccumulateInLedger() async {
    let polisher = GatedIntentService()
    let (c, _, _, _, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)             // 鎖定
    polisher.outcome = .newContent("第一句。")
    c.handleTranscript(.finalized("呃第一句"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "第一句。")
    polisher.outcome = .degraded(reason: "x")
    c.handleTranscript(.finalized("第二句原文"), at: 13.0)
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "第一句。第二句原文")   // degraded 以原文同步鏡像（不建版本）
    #expect(c.ledger.canUndo)
    // A4（M5）：canUndo 為真來自首句 newContent 的版本；degraded 那句只做鏡像同步、不佔版本，
    // 因此 undo 會直接回到首句之前（""），不會停在「第一句。」。
}

@MainActor
@Test func editCommandReplacesSessionAndRemovesCommandUtterance() async {
    let intent = GatedIntentService()
    let ax = FakeRangeReplacer()
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                      // 鎖定
    intent.outcome = .newContent("星期二開會。")
    c.handleTranscript(.finalized("星期二開會"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "星期二開會。")
    intent.outcome = .editedSession("星期三開會。")
    c.handleTranscript(.finalized("欸改成星期三"), at: 13.0)   // 指令話語（6 字）已上屏
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    #expect(intent.calls.last?.context.targetText == "星期二開會。")       // 呼叫帶 session 全文
    // issue #44：session 全文＋指令話語＝整個鏡像，一次 verified AX 替換；零鍵盤事件
    #expect(key.ops.last == .insert("欸改成星期三"))
    #expect(ax.calls.last?.expected == "星期二開會。欸改成星期三" && ax.calls.last?.new == "星期三開會。")
    #expect(c.ledger.sessionText == "星期三開會。")
    #expect(hud.states.contains(.notice("已修正")))
    #expect(hud.rescueNotices.isEmpty, "#61 反向守衛：已修正不是救援提示")
}

@MainActor
@Test func undoIntentRevertsLastCommit() async {
    let intent = GatedIntentService()
    let ax = FakeRangeReplacer()
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    intent.outcome = .newContent("星期二開會。")
    c.handleTranscript(.finalized("星期二開會"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    intent.outcome = .editedSession("星期三開會。")
    c.handleTranscript(.finalized("改成星期三"), at: 13.0)      // 5 字
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    intent.outcome = .undo
    c.handleTranscript(.finalized("復原上一步"), at: 15.0)      // 5 字
    c.tick(at: 16.6)
    await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "星期二開會。")
    #expect(key.ops.last == .insert("復原上一步"))
    #expect(ax.calls.last?.expected == "星期三開會。復原上一步" && ax.calls.last?.new == "星期二開會。")
    #expect(hud.states.contains(.notice("已復原")))
    #expect(c.ledger.canUndo)                        // 還能再復原回空
}

@MainActor
@Test func frozenSessionRefusesCorrection() async {
    let intent = GatedIntentService()
    let (c, _, _, key, _, hud) = makeController(polisher: intent)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    intent.outcome = .newContent("內容。")
    c.handleTranscript(.finalized("內容"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    c.userActivityDetected(at: 13.0)                 // 凍結
    intent.outcome = .editedSession("改壞。")
    c.handleTranscript(.finalized("改一下"), at: 13.5)
    c.tick(at: 15.1)
    await c.lastIntentTask?.value
    #expect(hud.states.contains(.notice("已凍結，未修正")))
    #expect(!key.ops.contains(.insert("改壞。")))
    #expect(c.ledger.sessionText == "內容。")         // 帳本未動
}


@MainActor
@Test func undoRequestedDuringLingerRevertsAndKeepsLinger() async {
    let intent = GatedIntentService()
    let ax = FakeRangeReplacer()
    let (c, _, asr, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    intent.outcome = .newContent("星期二開會。")
    c.handleTranscript(.finalized("星期二開會"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    intent.outcome = .editedSession("星期三開會。")
    c.handleTranscript(.finalized("改成星期三"), at: 13.0)
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    c.hotkeyPressed(at: 15.0)
    c.hotkeyReleased(at: 15.05)               // 鎖定中短按 → 結束
    asr.continuation?.finish()
    c.asrStreamEnded(at: 15.2)
    #expect(c.isLingering)
    c.undoRequested()                          // HUD 按鈕（無指令話語）
    #expect(key.ops.last == .insert("改成星期三"))
    #expect(ax.calls.last?.expected == "星期三開會。" && ax.calls.last?.new == "星期二開會。")
    #expect(c.ledger.sessionText == "星期二開會。")
    #expect(hud.states.contains(.notice("已復原")))
    #expect(c.isLingering)                     // 延續窗不因復原而中斷
}

@MainActor
@Test func undoRequestedWithNothingToUndoNotices() {
    let (c, _, _, key, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)                  // session 開了但沒有任何 commit
    c.undoRequested()
    #expect(hud.states.contains(.notice("沒有可復原的步驟")))
    #expect(key.ops.isEmpty)
}

@MainActor
@Test func undoRequestedMidUtteranceRefuses() {
    let (c, _, _, key, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("半句"), at: 10.5)   // 目前 utterance 尚未收尾
    c.undoRequested()
    #expect(hud.states.contains(.notice("說完這句再復原")))
    #expect(key.ops == [.insert("半句")])
}

@MainActor
@Test func undoRequestedWhenIdleIsNoop() {
    let (c, _, _, _, _, hud) = makeController()
    let statesBefore = hud.states.count
    c.undoRequested()
    #expect(hud.states.count == statesBefore)
}

@MainActor
@Test func secureFieldRefusesListening() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: true, caretLocation: nil)
    let (c, audio, _, _, _, hud) = makeController(fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    #expect(c.phase == .idle)
    #expect(audio.startCount == 0)                    // 不錄音（規格 §5.3）
    #expect(hud.states.contains(.notice("密碼欄位不聽寫")))
    #expect(!c.ledger.isActive)
}

@MainActor
@Test func axAnchorFlowsIntoCorrection() async {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: false, caretLocation: 42, fieldIdentity: FieldIdentity(token: 1))
    let ax = FakeRangeReplacer()                      // verify／replace 預設 .replaced
    let intent = GatedIntentService()
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    intent.outcome = .newContent("星期二開會。")
    c.handleTranscript(.finalized("星期二開會"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    intent.outcome = .editedSession("星期三開會。")
    c.handleTranscript(.finalized("欸改成星期三"), at: 13.0)
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    #expect(ax.verifyCalls.allSatisfy { $0.location == 42 })   // session 起點錨位流進 AX 路徑（首句潤飾與修正皆是）
    #expect(ax.calls.last?.location == 42)
    #expect(ax.calls.last?.expected == "星期二開會。欸改成星期三")   // session＋指令合併單一範圍（首句潤飾是 first，修正是 last）
    #expect(key.ops.last == .insert("欸改成星期三"))   // AX 單次整段替換：零退格（最後的鍵盤事件是指令原文上屏）
    #expect(c.ledger.sessionText == "星期三開會。")
    #expect(hud.states.contains(.notice("已修正")))
}

@MainActor
@Test func axMismatchFreezesSession() async {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: false, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))
    let ax = FakeRangeReplacer()
    let intent = GatedIntentService()
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    intent.outcome = .newContent("內容。")
    c.handleTranscript(.finalized("內容"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value                     // 首句潤飾先正常落定（它現在也走 AX）
    ax.verifyResult = .mismatch                       // 只對接下來的修正注入 mismatch
    intent.outcome = .editedSession("改。")
    c.handleTranscript(.finalized("改一下"), at: 13.0)
    let opsBefore = key.ops.count
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    #expect(hud.states.contains(.notice("欄位已被外部改動，本段停止修正")))
    #expect(c.ledger.frozen)
    #expect(key.ops.count == opsBefore)               // 指令話語留在欄位、分毫未動
    // 上一行才剛斷言指令話語仍在欄位上，鏡像就必須含它（issue #40）——否則它是帳本追蹤不到的孤兒。
    #expect(c.ledger.sessionText == "內容。改一下")
}

/// 迴歸：延續窗內點 HUD「復原」的接線危險——若滑鼠 leftMouseDown 被當成使用者活動先送進
/// userActivityDetected，會在 undo 之前 archiveSession（internalPhase→.idle、ledger 封存、HUD 隱藏），
/// 使隨後 FIFO 排隊的 undoRequested 命中 .idle → return（no-op）。
/// 此測試釘住 controller 端的危險順序；App 端由 HotkeyMonitor.shouldEmitUserActivityForMouse
/// 對落在自家 HUD 的點擊回傳 false 來阻斷（見 SaymendAppTests）。
@MainActor
@Test func lingerHUDClickSequence_userActivityBeforeUndoWouldBreakUndo() async {
    // 危險順序：使用者活動（未過濾的 HUD mouseDown）先到 → 封存 → undo 變 no-op
    do {
        let intent = GatedIntentService()
        let ax = FakeRangeReplacer()
        let (c, _, asr, key, _, _) = makeController(polisher: intent, rangeReplacer: ax)
        c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
        intent.outcome = .newContent("星期二開會。")
        c.handleTranscript(.finalized("星期二開會"), at: 11.0)
        c.tick(at: 12.6); await c.lastIntentTask?.value
        intent.outcome = .editedSession("星期三開會。")
        c.handleTranscript(.finalized("改成星期三"), at: 13.0)
        c.tick(at: 14.6); await c.lastIntentTask?.value
        c.hotkeyPressed(at: 15.0); c.hotkeyReleased(at: 15.05)
        asr.continuation?.finish(); c.asrStreamEnded(at: 15.2)
        #expect(c.isLingering)
        let opsBefore = key.ops.count, axBefore = ax.calls.count
        c.userActivityDetected(at: 15.3)           // 未過濾的 mouseDown → 立即封存
        #expect(!c.isLingering)                    // session 已封存
        c.undoRequested()                          // mouseUp 才觸發，命中 .idle → no-op
        #expect(key.ops.count == opsBefore && ax.calls.count == axBefore)   // 什麼都沒退，復原失效（危險已成立）
    }
    // 正確接線：HUD 點擊被 HotkeyMonitor 過濾（不送 userActivity），只送 undoRequested → 復原成立
    do {
        let intent = GatedIntentService()
        let ax = FakeRangeReplacer()
        let (c, _, asr, _, _, hud) = makeController(polisher: intent, rangeReplacer: ax)
        c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
        intent.outcome = .newContent("星期二開會。")
        c.handleTranscript(.finalized("星期二開會"), at: 11.0)
        c.tick(at: 12.6); await c.lastIntentTask?.value
        intent.outcome = .editedSession("星期三開會。")
        c.handleTranscript(.finalized("改成星期三"), at: 13.0)
        c.tick(at: 14.6); await c.lastIntentTask?.value
        c.hotkeyPressed(at: 15.0); c.hotkeyReleased(at: 15.05)
        asr.continuation?.finish(); c.asrStreamEnded(at: 15.2)
        #expect(c.isLingering)
        c.undoRequested()                          // 過濾後只剩這一路
        #expect(ax.calls.last?.expected == "星期三開會。" && ax.calls.last?.new == "星期二開會。")
        #expect(c.ledger.sessionText == "星期二開會。")
        #expect(hud.states.contains(.notice("已復原")))
        #expect(c.isLingering)                     // 復原不中斷延續窗
    }
}

@MainActor
@Test func isEngagedCoversFinishingAndLingeringWindows() {
    let (c, _, asr, _, _, _) = makeController()
    #expect(!c.isEngaged)
    c.hotkeyPressed(at: 10.0)
    #expect(c.isEngaged)                 // listening
    c.hotkeyReleased(at: 11.0)           // 長按結束 → finishing（排空窗）
    #expect(c.phase == .idle)            // 對外 phase 看不出 finishing——
    #expect(c.isEngaged)                 // ——但 app 層必須繼續吞 Esc、偵測使用者活動
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)           // → lingering
    #expect(c.isEngaged)
    c.tick(at: 19.5)                     // 延續窗過期封存
    #expect(!c.isEngaged)
}

// MARK: - 終審併發家族回歸測試（刻意在 LLM 在途時操作，不先 await）

@MainActor
@Test func undoRequestedWhileIntentInFlightRefuses() async {
    let intent = GatedIntentService()
    let ax = FakeRangeReplacer()                // 預設翻轉後 undo 走 AX；拿住它才能驗最後那次替換真的發生
    let (c, _, asr, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                 // 鎖定
    intent.outcome = .newContent("第一句。")
    c.handleTranscript(.finalized("第一句"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value              // 先落定一步，讓 canUndo 為真
    intent.gated = true                        // 下一句 LLM 卡住（在途）
    intent.outcome = .newContent("第二句。")
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.hotkeyPressed(at: 14.0)
    c.hotkeyReleased(at: 14.05)                // 結束 → 排空
    asr.continuation?.finish()
    c.asrStreamEnded(at: 14.2)                 // flush → 第二句 intent 在途 → lingering
    #expect(c.isLingering)
    #expect(c.pendingIntents == 1)
    let opsBefore = key.ops
    c.undoRequested()                          // 終審 critical 場景：在途時按復原
    #expect(hud.states.contains(.notice("說完這句再復原")))
    #expect(key.ops == opsBefore)              // 分毫未動——不可依過期長度退格
    intent.release()
    await c.lastIntentTask?.value
    #expect(c.ledger.sessionText == "第一句。第二句。")   // 在途句正常落定
    c.undoRequested()                          // 落定後復原恢復可用
    #expect(hud.states.contains(.notice("已復原")))
    #expect(c.ledger.sessionText == "第一句。")
    #expect(ax.calls.last?.expected == "第一句。第二句。" && ax.calls.last?.new == "第一句。")
}

@MainActor
@Test func staleGenerationOutcomeIsDropped() async {
    let intent = GatedIntentService()
    let (c, _, asr, key, _, _) = makeController(polisher: intent)
    c.hotkeyPressed(at: 10.0)
    intent.gated = true
    intent.outcome = .newContent("舊世代。")
    c.handleTranscript(.finalized("舊句"), at: 10.5)
    c.hotkeyReleased(at: 11.0)                 // 排空
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.1)                 // 舊句 intent 在途 → lingering
    c.userActivityDetected(at: 11.5)           // 點擊他處 → 封存
    #expect(!c.ledger.isActive)
    c.hotkeyPressed(at: 12.0)                  // 立刻開新 session（begin → 世代 +1）
    let opsBefore = key.ops
    intent.release()                            // 舊世代 outcome 這才回來
    await c.lastIntentTask?.value
    #expect(key.ops == opsBefore)              // 不得對新 session 的游標位置動手
    #expect(c.ledger.sessionText == "")        // 新帳本不受舊 outcome 鏡像污染
}

@MainActor
@Test func editedSessionWithStaleBasisDegradesToKeepRaw() async {
    let intent = GatedIntentService()
    let ax = FakeRangeReplacer()
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                 // 鎖定
    intent.gatedRaws = ["第一句"]              // 第一句卡住、第二句直通
    intent.outcomeByRaw = ["第一句": .newContent("第一句。"),
                           "欸改一下": .editedSession("被竄改的全文。")]
    c.handleTranscript(.finalized("第一句"), at: 11.0)
    c.tick(at: 12.6)                           // 第一句 intent 在途（gated）
    c.handleTranscript(.finalized("欸改一下"), at: 13.0)
    c.tick(at: 14.6)                           // 第二句（修正指令）以「不含第一句」的過期基準呼叫 LLM
    intent.release()                            // 放行第一句；套用串行化：第一句先落地、第二句後落地
    await c.lastIntentTask?.value
    // 第一句尾端已前進 → 就地回收成「第一句。」（M10-C）；修正因基準過期降級 keepRaw——重點：第一句沒有被抹掉、竄改全文沒落地
    #expect(c.ledger.sessionText == "第一句。欸改一下")
    #expect(!key.ops.contains(.insert("被竄改的全文。")))
    #expect(!ax.calls.contains { $0.new == "被竄改的全文。" })
    #expect(hud.states.contains(.notice("未修正（內容已變動，請再說一次）")))
    #expect(hud.rescueNotices.isEmpty, "#61 反向守衛：未修正提示不是救援提示")
    #expect(intent.calls.last?.context.targetText == "")   // 佐證：第二句呼叫時基準確實是過期的空全文
}

@MainActor
@Test func outcomesApplyInUtteranceOrderEvenIfLaterReturnsFirst() async {
    let intent = GatedIntentService()
    let ax = FakeRangeReplacer()
    let (c, _, _, _, _, _) = makeController(polisher: intent, rangeReplacer: ax)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    intent.gatedRaws = ["第一句"]              // 模擬第 N 句慢、第 N+1 句先返回
    intent.outcomeByRaw = ["第一句": .newContent("第一句。"),
                           "第二句": .newContent("第二句。")]
    c.handleTranscript(.finalized("第一句"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.tick(at: 14.6)
    intent.release()
    await c.lastIntentTask?.value
    // 串行化保證帳本與欄位順序一致：先一後二，不得左右對調。
    // 第一句尾端已前進 → 就地回收（M10-C，preservingCaret）；第二句仍在尾端 → 正常尾端替換。
    // 順序證據＝AX 驗證的先後：先驗第一句、再驗第二句。
    #expect(c.ledger.sessionText == "第一句。第二句。")
    #expect(ax.verifyCalls.map(\.expected) == ["第一句", "第二句"])
    #expect(ax.preservingCaretCalls.map(\.new) == ["第一句。"])
    #expect(ax.calls.map(\.new) == ["第二句。"])
}

@MainActor
@Test func escapeDuringFinishingCancelsAndArchives() {
    let (c, _, asr, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)                 // finishing（排空窗）
    #expect(c.isEngaged)
    c.escapePressed()                          // 排空窗按 Esc：中止排空、提前定稿
    #expect(asr.cancelCount == 1)
    #expect(!c.isEngaged)
    #expect(!c.ledger.isActive)
    #expect(hud.states.last == .hidden)
}

@MainActor
@Test func audioStartFailureLeavesNoOrphanLedger() {
    let (c, audio, _, _, _, hud) = makeController()
    audio.failNextStart = true
    c.hotkeyPressed(at: 10.0)
    #expect(c.phase == .idle)
    #expect(!c.ledger.isActive)                // 不留 idle＋isActive 孤兒（活動偵測在 idle 不設防）
    #expect(hud.states.contains(.notice("無法啟動麥克風")))
}

// MARK: - 選取即目標（規格 §3.6，M3 設計裁決 1–4）

/// 便利：帶選取的欄位快照
/// 有 AX 的選取欄位（issue #44 起帶 identity——沒有 identity 的話 replaceSelection 會走 .unsupported 降級）
private func selectionField(_ text: String, location: Int) -> FieldContext {
    FieldContext(hasFocusedElement: true, isSecure: false, caretLocation: location,
                 fieldIdentity: FieldIdentity(token: 1),
                 selectedRange: .init(location: location, length: text.utf16.count),
                 selectedText: text)
}

@MainActor
@Test func selectionEditCommandReplacesSelectionWithoutTyping() async {
    let intent = GatedIntentService()
    intent.outcome = .editedSession("正式問候語")
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("嗨大家好喔", location: 3)
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                     // 鎖定
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(key.ops.isEmpty)                       // 緩衝模式：全程零鍵盤事件
    #expect(ax.calls.count == 1)
    // 不可直接 `[0]`：`#expect` 失敗不會中止函式，count 不對時索引會讓整個測試行程以 signal 5
    // 結束、排在後面的測試全部沒跑（issue #68）。
    guard let axCall = ax.calls.first else {
        Issue.record("預期恰一次 AX 範圍替換；實際 \(ax.calls.count) 次")
        return
    }
    #expect(axCall.location == 3 && axCall.expected == "嗨大家好喔" && axCall.new == "正式問候語")
    #expect(c.ledger.sessionText == "正式問候語")
    #expect(c.ledger.canUndo)                      // 復原可回到原選取文字
    #expect(hud.states.contains(.notice("已替換選取")))
}

@MainActor
@Test func selectionNewContentAlsoReplacesSelection() async {
    let intent = GatedIntentService()
    intent.outcome = .newContent("大家好。")
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("嗨嗨", location: 0)
    let (c, _, _, key, _, _) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("大家好"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(ax.calls.last?.new == "大家好。")       // 取代選取（與選字後打字同語意）
    #expect(key.ops.isEmpty)
}

@MainActor
@Test func selectionIntentCarriesSelectionContext() async {
    let intent = GatedIntentService()
    let reader = FakeFieldReader()
    var field = selectionField("目標文字", location: 5)
    field.contextBefore = "前文"
    field.contextAfter = "後文"
    reader.context = field
    let (c, _, _, _, _, _) = makeController(polisher: intent, rangeReplacer: FakeRangeReplacer(), fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改一下"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    let ctx = intent.calls.last?.context
    #expect(ctx?.targetKind == .selection)
    #expect(ctx?.targetText == "目標文字")
    #expect(ctx?.contextBefore == "前文" && ctx?.contextAfter == "後文")
}

@MainActor
@Test(arguments: [false, true]) func selectionChangedAbandonsToClipboardAndArchives(earlierRescueInClipboard: Bool) async {
    let intent = GatedIntentService()
    intent.outcome = .editedSession("結果文字")
    let ax = FakeRangeReplacer()
    ax.verifyResult = .mismatch                    // 使用者點了別處，選取已變
    let reader = FakeFieldReader()
    reader.context = selectionField("原選取", location: 2)
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改一下"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(spy.texts == ["結果文字"])              // 結果進剪貼簿供貼上（規格 §3.6）
    #expect(key.ops.isEmpty)                       // 欄位分毫未動
    #expect(!c.ledger.isActive)                    // session 結束
    #expect(hud.states.contains(.notice(rescueNotice("選取已變動，結果已入剪貼簿", earlierRescueInClipboard))))
    #expect(hud.rescueNotices == [rescueNotice("選取已變動，結果已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
}

/// #21 裁定 2／#45：選取即目標在替換當下無法用 AX 確認選取（熱鍵按下時讀得到、替換時讀不到＝焦點已跑）——
/// 這是唯一無法用驗證救的刪字路徑。舊版用 OS「打字覆蓋選取」盲寫再凍結，可能把字打進錯的地方；
/// 改為不對欄位發任何事件、內容進剪貼簿（#42 起不會被 paste 還原洗掉）、提示、封存。
@MainActor
@Test(arguments: [false, true]) func selectionWithoutAXRescuesToClipboardWithoutTouchingTheField(earlierRescueInClipboard: Bool) async {
    let intent = GatedIntentService()
    intent.outcome = .newContent("替換文。")
    let reader = FakeFieldReader()
    reader.context = selectionField("舊字", location: 0)
    let paste = RecordingInserter()
    let clip = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let history = FakeHistory()
    let (c, _, _, key, _, hud) = makeController(polisher: intent, pasteInserter: paste, rangeReplacer: nil,
                                               clipboard: clip, fieldReader: reader, history: history)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("替換文"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(key.ops.isEmpty && paste.ops.isEmpty, "不得對欄位發任何事件；實際 key=\(key.ops) paste=\(paste.ops)")
    #expect(clip.texts == ["替換文。"])
    #expect(!c.ledger.isActive, "什麼都沒寫進欄位，session 沒有存在的理由")
    #expect(hud.states.contains(.notice(rescueNotice("無法替換選取，內容已入剪貼簿", earlierRescueInClipboard))))
    #expect(hud.rescueNotices == [rescueNotice("無法替換選取，內容已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.contains { $0.outcomeText == "unsupported" })
}

/// 同一件事從欄位實況看：選取原文一字不動、沒有任何 AX 寫入。
@MainActor
@Test(arguments: [false, true]) func selectionWithoutAXLeavesTheSelectedTextInPlace(earlierRescueInClipboard: Bool) async {
    let env = StatefulFieldEnvironment()
    env.axCapable = false
    env.addField("f", text: "前文舊字後文")
    env.select(in: "f", location: 2, length: 2)                  // 「舊字」
    let intent = GatedIntentService()
    intent.outcome = .newContent("新字")
    let clip = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, hud) = makeStatefulController(env: env, polisher: intent, clipboard: clip)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改成新字"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(env.text(in: "f") == "前文舊字後文", "舊版會用打字蓋選取寫成「前文新字後文」；實際 \(env.text(in: "f"))")
    #expect(env.axWrites.isEmpty)
    #expect(clip.texts == ["新字"])
    #expect(hud.states.contains(.notice(rescueNotice("無法替換選取，內容已入剪貼簿", earlierRescueInClipboard))))
    #expect(hud.rescueNotices == [rescueNotice("無法替換選取，內容已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
}

/// 同世代第二句的緩衝 outcome：第一句已把內容救進剪貼簿並封存，第二句回來時不得再救一次——
/// 剪貼簿只有一格，再救等於把使用者剛被告知「已入剪貼簿」的那份蓋掉（與 selectionChanged 同規則：只救一份）。
@MainActor
@Test func selectionWithoutAXRescuesOnlyTheFirstBufferedOutcome() async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["第二句"]                    // 只卡第二句：首句立即回
    intent.outcomeByRaw = ["改成新字": .newContent("新字"), "第二句": .newContent("補充內容。")]
    let reader = FakeFieldReader()
    reader.context = selectionField("舊字", location: 0)
    let spy = ClipboardSpy()
    let (c, _, _, key, _, _) = makeController(polisher: intent, rangeReplacer: nil, clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改成新字"), at: 11.0)
    c.tick(at: 12.6)                                // 首句：緩衝＋建 task
    let first = c.lastIntentTask
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.tick(at: 14.6)                                // 第二句：仍 .selectionPending → 緩衝（wasBuffered）
    await first?.value                              // 首句：.unsupported → 救援＋封存
    #expect(spy.texts == ["新字"] && !c.ledger.isActive)
    intent.release()                                // 第二句此刻才回來：session 已封存、本世代已救過一份
    await c.lastIntentTask?.value
    #expect(spy.texts == ["新字"], "第二句不得再救一次蓋掉第一份；實際 \(spy.texts)")
    #expect(key.ops.isEmpty)
}

@MainActor
@Test func selectionEscDiscardsBufferWithoutBackspace() {
    let intent = GatedIntentService()
    let reader = FakeFieldReader()
    reader.context = selectionField("選取", location: 0)
    let (c, _, _, key, _, _) = makeController(polisher: intent, rangeReplacer: FakeRangeReplacer(), fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("講到一半"), at: 11.0)
    c.escapePressed()
    #expect(key.ops.isEmpty)                       // 螢幕上本來就沒字，不得退格
}

@MainActor
@Test func selectionVolatileShowsSelectionListeningHUD() {
    let intent = GatedIntentService()
    let reader = FakeFieldReader()
    reader.context = selectionField("選取", location: 0)
    let (c, _, _, _, _, hud) = makeController(polisher: intent, rangeReplacer: FakeRangeReplacer(), fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.volatile("欸"), at: 11.0)
    #expect(hud.states.contains(.selectionListening(mode: .locked, volatile: "欸")))
}

@MainActor
@Test func selectionUndoAfterReplaceRestoresOriginalText() async {
    let intent = GatedIntentService()
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"), "復原上一步": .undo]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let (c, _, _, _, _, _) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value                   // 首句落地，session 轉常規
    c.handleTranscript(.finalized("復原上一步"), at: 14.0)
    c.tick(at: 15.6)
    await c.lastIntentTask?.value
    #expect(ax.calls.last?.new == "原文字")          // 復原＝物理換回原選取文字
    #expect(c.ledger.sessionText == "原文字")
}

@MainActor
@Test func secureFieldWinsOverSelection() {
    let intent = GatedIntentService()
    let reader = FakeFieldReader()
    var field = selectionField("password123", location: 0)
    field.isSecure = true
    reader.context = field
    let (c, audio, _, _, _, _) = makeController(polisher: intent, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    #expect(audio.startCount == 0)                  // 不錄音（M2 既有行為，選取不得繞過）
    #expect(!c.ledger.isActive)
}

// MARK: - 選取 session 進階：在途後續句、凍結競態、延續窗（Task 6）

@MainActor
@Test func bufferedSecondUtteranceAppendsAfterSelectionReplaced() async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["改正式一點"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"),
                           "然後補一句": .newContent("補充內容。")]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let (c, _, _, key, _, _) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)                                // 首句在途（gated）
    c.handleTranscript(.finalized("然後補一句"), at: 13.0)
    c.tick(at: 14.6)                                // 第二句也被緩衝（key.ops 仍空）
    #expect(key.ops.isEmpty)
    intent.release()                                // 放行首句；串行化：首句先落地
    await c.lastIntentTask?.value
    #expect(ax.calls.first?.new == "正式版")         // 首句：AX 替換選取
    // makeController 的 pasteThreshold 預設 100：5 字必走 keystroke（此斷言依賴該預設；
    // paste/keystroke 門檻切換行為本身由 InsertionTests 的 fallback 測試涵蓋）
    #expect(key.ops == [.insert("補充內容。")])      // 第二句：緩衝落地＝直接鍵入接在 span 尾端
    #expect(c.ledger.sessionText == "正式版補充內容。")
}

@MainActor
@Test func bufferedUndoAfterSelectionReplaceRevertsToOriginal() async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["改正式一點"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"),
                           "復原上一步": .undo]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let (c, _, _, key, _, _) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)                                // 首句在途（gated）
    c.handleTranscript(.finalized("復原上一步"), at: 13.0)
    c.tick(at: 14.6)                                // undo 句也被緩衝（首句尚未落地）
    intent.release()
    await c.lastIntentTask?.value
    // 串行化：首句先替換選取（counter 前進），緩衝 undo 句再以「現時」counter 快照執行——
    // 若誤用該句的舊快照，counter 過期會被 tailAdvanced 擋下、復原永遠失敗（互審 finding）
    #expect(ax.calls.first?.new == "正式版")
    #expect(ax.calls.last?.new == "原文字")
    #expect(c.ledger.sessionText == "原文字")
    #expect(key.ops.isEmpty)                        // 全程零鍵盤事件
}

@MainActor
@Test func bufferedUtteranceAfterAbandonIsDropped() async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["改正式一點"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"),
                           "第二句": .newContent("第二句。")]
    let ax = FakeRangeReplacer()
    ax.verifyResult = .mismatch                     // 首句落地時發現選取已變 → 放棄＋封存
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 0)
    let spy = ClipboardSpy()
    let (c, _, _, key, _, _) = makeController(polisher: intent, rangeReplacer: ax, clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.tick(at: 14.6)
    intent.release()
    await c.lastIntentTask?.value
    #expect(key.ops.isEmpty)                        // 封存後第二句被 isActive 守衛丟棄，欄位分毫未動
    #expect(spy.texts == ["正式版"])
}

@MainActor
@Test(arguments: [false, true]) func freezeDuringSelectionPendingAbandonsToClipboard(earlierRescueInClipboard: Bool) async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["改正式一點"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版")]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 0)
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)                                // 在途
    c.userActivityDetected(at: 13.0)                // 使用者動了鍵盤／滑鼠：聽寫中＝凍結
    intent.release()
    await c.lastIntentTask?.value
    #expect(ax.calls.isEmpty && key.ops.isEmpty)    // 凍結後不得替換（選取完整性不明）
    #expect(spy.texts == ["正式版"])
    #expect(hud.rescueNotices == [rescueNotice("選取已變動，結果已入剪貼簿", earlierRescueInClipboard)], "#61：凍結時放棄替換同樣走救援提示")
}

@MainActor
@Test(arguments: [false, true]) func frozenAfterSelectionReplacedRescuesBufferedNewContentToClipboard(earlierRescueInClipboard: Bool) async {
    // Freeze-race（終審 finding）：首句替換選取成功後轉 .tail、帳本仍活著（未凍結）；
    // 第二句在首句 LLM 在途時就被緩衝（wasBuffered=true）。首句落地後、第二句 LLM 尚未回來時
    // 使用者手動活動觸發凍結——第二句的緩衝 .newContent 落地必須守 frozen（規格 §3.4「文字定稿、不再改寫」），
    // 不得再 insertDetached 合成鍵入（游標可能已被使用者移走），改走剪貼簿急救。
    let intent = GatedIntentService()
    intent.gatedRaws = ["第二句"]                    // 只卡第二句：首句立即回、可在凍結前落地
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"),
                           "第二句": .newContent("補充內容。")]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)                                // 首句：緩衝＋建 task（body 尚未跑）
    let first = c.lastIntentTask
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.tick(at: 14.6)                                // 第二句：仍 .selectionPending → 緩衝（wasBuffered=true）
    await first?.value                              // 放行首句：AX 替換選取→ .tail、commit「正式版」、未凍結；第二句卡在 LLM gate
    #expect(c.ledger.sessionText == "正式版")
    c.userActivityDetected(at: 15.0)               // 首句落地後、第二句在途時：使用者動手＝凍結
    #expect(c.ledger.frozen)
    intent.release()                                // 放行第二句 LLM → dispatch 走緩衝 .newContent 路徑（此時已凍結）
    await c.lastIntentTask?.value
    #expect(key.ops.isEmpty)                        // 凍結後緩衝句不得合成鍵入到欄位（write-after-hands-off）
    #expect(spy.texts == ["補充內容。"])            // 改走剪貼簿急救
    #expect(c.ledger.sessionText == "正式版")       // dispatch 未改動已定稿文字
    #expect(hud.states.contains(.notice(rescueNotice("已凍結，內容已入剪貼簿", earlierRescueInClipboard))))
    #expect(hud.rescueNotices == [rescueNotice("已凍結，內容已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
}

/// 緩衝句 `insertDetached` 拋錯（緩衝句的 catch 出口）：內容救進剪貼簿、以救援提示呈現（issue #61）。
/// 時序骨架比照上一條：首句替換選取、第二句緩衝，首句落地後才放行第二句——這時讓主 inserter 與備援都失敗。
@MainActor
@Test(arguments: [false, true]) func bufferedNewContentInsertFailureRescuesWithRescueNotice(earlierRescueInClipboard: Bool) async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["第二句"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"),
                           "第二句": .newContent("補充內容。")]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let paste = RecordingInserter()
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, _, key, _, hud) = makeController(polisher: intent, pasteInserter: paste, rangeReplacer: ax,
                                                clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)                                // 首句：緩衝＋建 task
    let first = c.lastIntentTask
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.tick(at: 14.6)                                // 第二句：仍 .selectionPending → 緩衝
    await first?.value
    #expect(c.ledger.sessionText == "正式版", "前提：首句已替換選取、轉回 .tail")
    key.failInsertsRemaining = 1                    // 主 inserter 與備援都失敗 → 走 catch 出口
    paste.failInsertsRemaining = 1
    intent.release()
    await c.lastIntentTask?.value
    #expect(key.ops.isEmpty && paste.ops.isEmpty, "前提：一個字都沒進欄位")
    #expect(spy.texts == ["補充內容。"], "內容救進剪貼簿")
    #expect(hud.rescueNotices == [rescueNotice("插入失敗，內容已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
    #expect(c.ledger.sessionText == "正式版", "沒落地就不得進帳本")
}

/// 緩衝句 `.degraded`：緩衝句從未上屏，降級＝轉錄原文救進剪貼簿、以救援提示呈現（issue #61）。
@MainActor
@Test(arguments: [false, true]) func bufferedDegradedRescuesTheTranscriptWithRescueNotice(earlierRescueInClipboard: Bool) async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["第二句"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版"),
                           "第二句": .degraded(reason: "逾時 5 秒")]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, _, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax, clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)
    let first = c.lastIntentTask
    c.handleTranscript(.finalized("第二句"), at: 13.0)
    c.tick(at: 14.6)
    await first?.value
    #expect(c.ledger.sessionText == "正式版", "前提：首句已替換選取、轉回 .tail")
    intent.release()
    await c.lastIntentTask?.value
    #expect(spy.texts == ["第二句"], "降級：轉錄原文救進剪貼簿")
    #expect(hud.rescueNotices == [rescueNotice("未處理（逾時 5 秒），轉錄已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
    #expect(key.ops.isEmpty, "緩衝句從未上屏，降級也不得補打")
}

@MainActor
@Test func lingerResumeKeepsSelectionPendingTarget() async {
    let intent = GatedIntentService()
    intent.outcome = .editedSession("正式版")
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let (c, _, asr, key, _, _) = makeController(polisher: intent, rangeReplacer: ax, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.5)   // 按住模式，沒說話就放開
    asr.continuation?.finish()
    c.asrStreamEnded(at: 10.6)                      // 進延續窗（ledger 帶著選取種子活著）
    #expect(c.isLingering)
    c.hotkeyPressed(at: 12.0); c.hotkeyReleased(at: 12.1)   // 延續窗內再按＝resume
    c.handleTranscript(.finalized("改正式一點"), at: 13.0)
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    #expect(ax.calls.last?.new == "正式版")          // resume 後選取目標仍有效
    #expect(key.ops.isEmpty)
}

/// 實機驗收缺口（M3 驗收項 4）：說完指令→放開→進延續窗→點別處（延續窗活動＝立即封存）
/// →LLM 此刻才回來。封存後的緩衝 outcome 不得無聲蒸發——原文從未上屏，丟棄＝使用者白說話。
@MainActor
@Test(arguments: [false, true]) func selectionOutcomeAfterLingerArchiveRescuesToClipboard(earlierRescueInClipboard: Bool) async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["改正式一點"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版")]
    let ax = FakeRangeReplacer()
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, asr, key, _, hud) = makeController(polisher: intent, rangeReplacer: ax,
                                                  clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("改正式一點"), at: 10.5)
    c.hotkeyReleased(at: 11.0)                      // 長按放開 → 排空
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.1)                      // 排空結束 → 延續窗（LLM 在途）
    #expect(c.isLingering)
    c.userActivityDetected(at: 11.5)                // 延續窗點別處 ＝ 立即封存
    #expect(!c.ledger.isActive)
    intent.release()                                // LLM 結果此刻才回來
    await c.lastIntentTask?.value
    #expect(spy.texts == ["正式版"])                 // 結果救進剪貼簿（規格 §3.6）
    #expect(key.ops.isEmpty)                        // 欄位分毫未動
    #expect(hud.states.contains(.notice(rescueNotice("選取已變動，結果已入剪貼簿", earlierRescueInClipboard))))
    #expect(hud.rescueNotices == [rescueNotice("選取已變動，結果已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
    #expect(ax.calls.isEmpty)                       // 封存後不得再碰選取
}

// MARK: - M2 債清償：密碼欄位聽寫中切入、剪貼簿急救

@MainActor
@Test func secureFieldMidSessionStopsInsertionAndSession() {
    let intent = GatedIntentService()
    let reader = FakeFieldReader()
    let (c, audio, asr, key, _, hud) = makeController(polisher: intent, fieldReader: reader)
    c.hotkeyPressed(at: 10.0); c.hotkeyReleased(at: 10.1)      // 鎖定
    c.handleTranscript(.finalized("正常內容"), at: 11.0)
    #expect(key.ops == [.insert("正常內容")])
    reader.context = FieldContext(hasFocusedElement: true, isSecure: true)   // 焦點移進密碼欄
    c.handleTranscript(.finalized("這段不可上屏"), at: 12.0)
    #expect(key.ops == [.insert("正常內容")])                   // 一個字都不准再進欄位
    #expect(!c.ledger.isActive)                                 // session 硬停
    #expect(audio.stopCount == 1)                               // 不再錄音（規格 §5.3）
    #expect(asr.cancelCount == 1)
    #expect(hud.states.contains(.notice("密碼欄位不聽寫")))
}


/// 規格 §4.5「per-session 臨時覆蓋」：session 結束（封存）即失效
@MainActor
@Test func sessionLanguageOverrideClearsOnArchive() {
    let (c, _, asr, _, _, _) = makeController()
    c.settings.sessionLanguageOverride = .english
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)                      // 長按結束 → 排空
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.1)                      // 延續窗（session 未結束，覆蓋仍在）
    #expect(c.settings.sessionLanguageOverride == .english)
    c.escapePressed()                               // 延續窗 Esc ＝ 封存
    #expect(c.settings.sessionLanguageOverride == nil)
}

/// 設計裁決 4「archive 時自動清除」：聽寫中 Esc 中止也是封存路徑，須清除 session 級語系覆蓋
@MainActor
@Test func sessionLanguageOverrideClearsOnEscapeAbortDuringListening() {
    let (c, _, _, _, _, _) = makeController()
    c.settings.sessionLanguageOverride = .english
    c.hotkeyPressed(at: 10.0)                        // 聽寫中（hold）
    c.handleTranscript(.finalized("測試"), at: 10.5)
    c.escapePressed()                               // 聽寫中 Esc ＝ 中止並封存
    #expect(c.settings.sessionLanguageOverride == nil)
}

/// 設計裁決 4：延續窗中改在密碼欄按下＝封存前一 session，session 級語系覆蓋須一併清除
@MainActor
@Test func sessionLanguageOverrideClearsWhenSecureFieldAbortsPendingSession() {
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: false, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))
    let (c, _, asr, _, _, _) = makeController(fieldReader: reader)
    c.settings.sessionLanguageOverride = .english
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.2)                      // 延續窗（覆蓋仍在）
    reader.context = FieldContext(hasFocusedElement: true, isSecure: true)
    c.hotkeyPressed(at: 12.0)                       // 密碼欄按下＝封存前一 session
    #expect(c.settings.sessionLanguageOverride == nil)
}

/// 設計裁決 4：麥克風啟動失敗＝session 夭折封存，session 級語系覆蓋須清除
@MainActor
@Test func sessionLanguageOverrideClearsOnMicFailure() {
    let (c, audio, _, _, _, _) = makeController()
    c.settings.sessionLanguageOverride = .english
    audio.failNextStart = true
    c.hotkeyPressed(at: 10.0)                        // 麥克風啟動失敗
    #expect(c.settings.sessionLanguageOverride == nil)
}

/// M5 SPEC §3.2：session 級核心模式覆蓋隨 archive 一併清除（比照 sessionLanguageOverride）
@MainActor
@Test func archiveSessionClearsSessionCoreModeID() {
    let (c, _, _, _, _, _) = makeController()
    c.settings.sessionCoreModeID = PromptAssembler.assistantMode.id
    c.hotkeyPressed(at: 10.0)                        // 聽寫中（hold）
    c.handleTranscript(.finalized("測試"), at: 10.5)
    c.escapePressed()                               // 聽寫中 Esc ＝ 中止並封存
    #expect(c.settings.sessionCoreModeID == nil)
}

// MARK: - Task 9：歷史記錄、OCR 注入、前景 App 上下文

@MainActor
@Test func historyRecordsSessionExchangeAndFinalText() async {
    let intent = GatedIntentService()
    intent.outcome = .newContent("你好。")
    let history = FakeHistory()
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1),
                                  frontAppBundleID: "com.apple.TextEdit", frontAppName: "TextEdit")
    let (c, _, asr, _, _, _) = makeController(polisher: intent, fieldReader: reader, history: history)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("呃你好"), at: 10.5)
    c.hotkeyReleased(at: 11.0)
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.1)
    await c.lastIntentTask?.value
    c.escapePressed()                                // 延續窗 Esc＝封存＝定稿入史
    #expect(history.sessions.count == 1)
    #expect(history.exchanges.count == 1)
    #expect(history.finished.count == 1)
    // 三個 count 先各斷一次（失敗訊息仍分得出是哪一個集合不對），再一次取三筆。
    // 不可直接 `[0]`：`#expect` 失敗不會中止函式，任一 count 不對時索引會讓整個測試行程
    // 以 signal 5 結束、排在後面的測試全部沒跑（issue #68）。
    guard let session = history.sessions.first,
          let exchange = history.exchanges.first,
          let finished = history.finished.first else {
        Issue.record("預期 session／exchange／finished 各恰一筆；實際 \(history.sessions.count)／\(history.exchanges.count)／\(history.finished.count)")
        return
    }
    #expect(session.appBundleID == "com.apple.TextEdit")
    #expect(session.appName == "TextEdit")
    #expect(session.targetKind == "tail")
    #expect(exchange.utteranceRaw == "呃你好")
    #expect(exchange.outcomeKind == "newContent")
    #expect(exchange.outcomeText == "你好。")
    #expect(finished.finalText == "你好。")
}

@MainActor
@Test func historyDisabledRecordsNothing() async {
    let intent = GatedIntentService()
    let history = FakeHistory()
    let (c, _, _, _, _, _) = makeController(polisher: intent, history: history)
    c.settings.historyEnabled = false
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("字"), at: 10.5)
    c.tick(at: 12.1)
    await c.lastIntentTask?.value
    c.escapePressed()
    #expect(history.sessions.isEmpty && history.exchanges.isEmpty && history.finished.isEmpty)
}

@MainActor
@Test func secureFieldLeavesNoHistory() {
    let history = FakeHistory()
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: true)
    let (c, _, _, _, _, _) = makeController(fieldReader: reader, history: history)
    c.hotkeyPressed(at: 10.0)                        // 密碼欄位：不開 session
    #expect(history.sessions.isEmpty)                // 規格 §5.3 不留歷史
}

@MainActor
@Test func ocrFallbackRunsWhenAXContextMissingAndFeedsContext() async {
    let intent = GatedIntentService()
    var ocrCalls = 0
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))   // 無前後文
    let (c, _, _, _, _, _) = makeController(polisher: intent, fieldReader: reader,
                                            contextOCR: { ocrCalls += 1; return "螢幕參考" })
    c.settings.ocrContextMode = .fallback
    c.hotkeyPressed(at: 10.0)
    await c.ocrTask?.value                           // 等非同步 OCR 落地
    c.handleTranscript(.finalized("你好"), at: 10.5)
    c.tick(at: 12.1)
    await c.lastIntentTask?.value
    #expect(ocrCalls == 1)
    #expect(intent.calls.last?.context.ocrText == "螢幕參考")
}

@MainActor
@Test func ocrFallbackSkippedWhenAXContextPresent() async {
    let intent = GatedIntentService()
    var ocrCalls = 0
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 3, fieldIdentity: FieldIdentity(token: 1), contextBefore: "前文")
    let (c, _, _, _, _, _) = makeController(polisher: intent, fieldReader: reader,
                                            contextOCR: { ocrCalls += 1; return "不該用到" })
    c.settings.ocrContextMode = .fallback
    c.hotkeyPressed(at: 10.0)
    #expect(c.ocrTask == nil)
    #expect(ocrCalls == 0)                           // 僅備援：AX 讀得到＝不動用 OCR（規格 §4.7 降級序）
}

@MainActor
@Test func ocrAlwaysRunsEvenWhenAXContextPresentAndKeepsBoth() async {
    let intent = GatedIntentService()
    var ocrCalls = 0
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 3, fieldIdentity: FieldIdentity(token: 1),
                                  contextBefore: "前文", contextAfter: "後文")
    let (c, _, _, _, _, _) = makeController(polisher: intent, fieldReader: reader,
                                            contextOCR: { ocrCalls += 1; return "聊天上方訊息" })
    c.settings.ocrContextMode = .always
    c.hotkeyPressed(at: 10.0)
    await c.ocrTask?.value
    c.handleTranscript(.finalized("你好"), at: 10.5)
    c.tick(at: 12.1)
    await c.lastIntentTask?.value
    #expect(ocrCalls == 1)
    // 一律附加：OCR 與 AX 前後文同時送進語境，互不取代
    #expect(intent.calls.last?.context.ocrText == "聊天上方訊息")
    #expect(intent.calls.last?.context.contextBefore == "前文")
    #expect(intent.calls.last?.context.contextAfter == "後文")
}

@MainActor
@Test func ocrOffNeverCapturesEvenWithoutAXContext() async {
    let intent = GatedIntentService()
    var ocrCalls = 0
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))   // 無前後文
    let (c, _, _, _, _, _) = makeController(polisher: intent, fieldReader: reader,
                                            contextOCR: { ocrCalls += 1; return "不該用到" })
    #expect(c.settings.ocrContextMode == .off)       // 預設即關閉
    c.hotkeyPressed(at: 10.0)
    #expect(c.ocrTask == nil)
    #expect(ocrCalls == 0)
}

@MainActor
@Test func frontAppNameFlowsIntoIntentContext() async {
    let intent = GatedIntentService()
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, frontAppName: "Slack")
    let (c, _, _, _, _, _) = makeController(polisher: intent, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("哈囉"), at: 10.5)
    c.tick(at: 12.1)
    await c.lastIntentTask?.value
    #expect(intent.calls.last?.context.frontAppName == "Slack")
}

@MainActor
@Test func degradedNoticeCarriesReason() async {
    let polisher = GatedIntentService()
    polisher.outcome = .degraded(reason: "逾時 3 秒")
    let (c, _, _, _, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("原文"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    #expect(hud.states.contains(.notice("未潤飾（逾時 3 秒）")))   // M5 誤診教訓：真因必須上 HUD
}

// MARK: - M7 §4 插入層事件補列

@MainActor
@Test func counterMismatchRecordsInsertSkipped() async {
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let history = FakeHistory()
    // 無 anchor → 過期尾端回收不可用，才會走到 counterMismatch 的 keepRaw（有 anchor 時會就地回收，見 lateArrivingPolishIsRecoveredInPlace）
    let (c, _, _, _, _, _) = makeController(polisher: polisher, fieldReader: FakeFieldReader(), history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)                                   // 潤飾發出（被 gate 卡住）
    c.handleTranscript(.finalized("第二段"), at: 13.0)  // 尾端前進 → counter mismatch
    polisher.release()
    await c.lastIntentTask?.value
    let events = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(events.count == 1)
    guard let event = events.first else {
        Issue.record("預期恰一列 insertSkipped；實際 \(events.count) 列")   // 直接索引會崩掉整輪（issue #68）
        return
    }
    #expect(event.outcomeText == "counterMismatch")
    #expect(event.utteranceRaw == "第一段")
}



@MainActor
@Test func basisExpiredRecordsInsertSkipped() async {
    // basisExpired 防的是「前句在途時 edit 捕捉過期基準」；後句插隊被串行化排除
    // （DictationController.swift:472 `_ = await previous?.value`——apply 一律依句序）。
    // 故時序是：首句 newContent 卡 gate → edit 在此刻捕捉 sessionBefore（此時仍為空）
    // → 放行首句先落地改變 sessionText → edit dispatch 時基準已過期。
    let polisher = GatedIntentService()
    polisher.outcomeByRaw = ["首句": .newContent("首句。"),
                             "改一下": .editedSession("首句改。")]
    polisher.gatedRaws = ["首句"]
    let history = FakeHistory()
    let (c, _, _, _, _, _) = makeController(polisher: polisher, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("首句"), at: 11.0)
    c.tick(at: 12.6)                                    // 首句 newContent 發出、卡 gate
    c.handleTranscript(.finalized("改一下"), at: 13.0)
    c.tick(at: 14.6)                                    // edit 捕捉 sessionBefore == ""（首句尚未落地）
    polisher.release()                                  // 首句落地 → sessionText 變 "首句。"
    await c.lastIntentTask?.value                       // edit dispatch → 基準過期
    let events = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(events.contains { $0.outcomeText == "basisExpired" })
}

@MainActor
@Test func insertEventsRespectHistoryGate() async {
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let history = FakeHistory()
    let (c, _, _, _, _, _) = makeController(polisher: polisher, history: history)
    c.settings.historyEnabled = false
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)
    c.handleTranscript(.finalized("第二段"), at: 13.0)
    polisher.release()
    await c.lastIntentTask?.value
    #expect(history.exchanges.isEmpty)                   // gate 關閉：連 insert 事件也不記
}

@MainActor
@Test func insertEventsStopWhenHistoryDisabledMidSession() async {
    // 釘住 recordInsertEvent 的 settings.historyEnabled 檢查本身。
    // insertEventsRespectHistoryGate 是「開場前就關」，那條路徑 historySessionID 根本不會建立
    // （DictationController.swift:350），單靠 `let hid = historySessionID` 就擋住了——
    // 唯有「session 已有 ID、聽寫中途 toggle off」才真正依賴 historyEnabled 這個條件。
    let polisher = GatedIntentService()
    polisher.gated = true
    polisher.outcome = .newContent("第一段。")
    let history = FakeHistory()
    let (c, _, _, _, _, _) = makeController(polisher: polisher, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)                           // historyEnabled 預設 true → session ID 建立
    #expect(c.settings.historyEnabled)
    #expect(history.sessions.count == 1)                 // 前提：session 列已寫（ID 存在）
    c.handleTranscript(.finalized("第一段"), at: 11.0)
    c.tick(at: 12.6)                                     // 潤飾發出（被 gate 卡住）
    c.handleTranscript(.finalized("第二段"), at: 13.0)    // 尾端前進 → 待會會走 counterMismatch
    c.settings.historyEnabled = false                    // 聽寫中途關閉歷史
    polisher.release()
    await c.lastIntentTask?.value
    let inserts = history.exchanges.filter {
        $0.outcomeKind == "insertSkipped" || $0.outcomeKind == "insertFailed"
    }
    #expect(inserts.isEmpty)                             // 中途關閉後不得再補列（beginSession 列不在 exchanges）
}

@MainActor
@Test func correctionTailAdvancedRecordsCounterMismatch() async {
    let polisher = GatedIntentService()
    polisher.outcomeByRaw = ["首句": .newContent("首句。"),
                             "改一下": .editedSession("首句改。")]
    polisher.gatedRaws = ["改一下"]
    let history = FakeHistory()
    let (c, _, _, _, _, _) = makeController(polisher: polisher, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("首句"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value                       // 首句落定
    c.handleTranscript(.finalized("改一下"), at: 13.0)
    c.tick(at: 14.6)                                    // edit 卡 gate；指令話語已上屏
    c.handleTranscript(.finalized("再來一句"), at: 15.0)  // counter 前進
    polisher.release()
    await c.lastIntentTask?.value
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.contains { $0.outcomeText == "counterMismatch" })
}


@MainActor
@Test func selectionChangedRecordsInsertSkipped() async {
    let intent = GatedIntentService()
    intent.outcome = .editedSession("正式問候語")
    let ax = FakeRangeReplacer()
    ax.verifyResult = .mismatch                          // 選取已變動
    let history = FakeHistory()
    let reader = FakeFieldReader()
    reader.context = selectionField("既有選取", location: 0)
    let (c, _, _, _, _, _) = makeController(polisher: intent, rangeReplacer: ax,
                                            fieldReader: reader, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("改正式一點"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.contains { $0.outcomeText == "selectionChanged" })
}

@MainActor
@Test func correctionFieldMismatchRecordsAndFreezes() async {
    let polisher = GatedIntentService()
    polisher.outcomeByRaw = ["首句": .newContent("首句。"),
                             "改一下": .editedSession("首句改。")]
    let ax = FakeRangeReplacer()
    let history = FakeHistory()
    // .fieldMismatch 只在 AX 路徑成立（InsertionCoordinator.swift:127 需 axAnchor 非 nil），
    // 故必須給有 caretLocation 的 fieldReader——比照 axMismatchFreezesSession 的構造。
    let reader = FakeFieldReader()
    reader.context = FieldContext(hasFocusedElement: true, isSecure: false, caretLocation: 0, fieldIdentity: FieldIdentity(token: 1))
    let (c, _, _, _, _, _) = makeController(polisher: polisher, rangeReplacer: ax,
                                            fieldReader: reader, history: history)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.finalized("首句"), at: 11.0)
    c.tick(at: 12.6)
    await c.lastIntentTask?.value                       // 首句落定
    ax.verifyResult = .mismatch                         // 欄位被外部改動
    c.handleTranscript(.finalized("改一下"), at: 13.0)
    c.tick(at: 14.6)
    await c.lastIntentTask?.value
    let skipped = history.exchanges.filter { $0.outcomeKind == "insertSkipped" }
    #expect(skipped.contains { $0.outcomeText == "fieldMismatch" })
    #expect(c.ledger.frozen)                            // 既有行為不變：mismatch 即凍結
}


// MARK: - M8：批次 ASR 引擎的兩個新事件

@MainActor
@Test func unknownTranscriptEventsDoNotDisturbSession() async {
    // Task 3 階段：新 case 存在但尚未處理——既有行為（原文照常上屏）必須完全不受影響
    let polisher = GatedIntentService()
    polisher.gated = true
    let (c, _, _, key, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.transcribing, at: 10.5)
    c.handleTranscript(.finalized("原文"), at: 11.0)
    #expect(key.ops == [.insert("原文")])
}

@MainActor
@Test func failedEventStopsAudioArchivesAndNotifiesInOrder() async {
    let polisher = GatedIntentService()
    let (c, audio, _, key, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)                        // 仍按著熱鍵（mid-press）
    c.handleTranscript(.transcribing, at: 11.0)
    c.handleTranscript(.failed(reason: "無法連線"), at: 11.5)

    // 坑 2：麥克風必須停（archiveSession 自己不會 stop）
    #expect(audio.stopCount == 1)
    // 坑 1：封存而非 lingering
    #expect(c.phase == .idle)
    #expect(!hud.states.contains(.lingering))
    // 坑 3：notice 必須在 archiveSession 發出的 .hidden 之後，否則被蓋掉
    let hiddenIdx = hud.states.lastIndex(of: .hidden)
    let noticeIdx = hud.states.lastIndex(of: .notice("辨識失敗（無法連線）"))
    #expect(hiddenIdx != nil && noticeIdx != nil)
    #expect(noticeIdx! > hiddenIdx!)
    // 不上屏
    #expect(key.ops.isEmpty)
}

@MainActor
@Test func failedEventLeavesNoLedgerVersion() async {
    let polisher = GatedIntentService()
    let (c, _, _, _, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.failed(reason: "HTTP 500"), at: 11.0)
    #expect(c.ledger.sessionText == "")
    #expect(c.ledger.canUndo == false)
}

@MainActor
@Test func hotkeyReleaseAfterFailedDoesNotDoubleStopAudio() async {
    // 坑 2 的延伸：failed 已封存並 stop，之後放開熱鍵不得重複 stop
    let polisher = GatedIntentService()
    let (c, audio, _, _, _, _) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.failed(reason: "無法連線"), at: 11.0)
    #expect(audio.stopCount == 1)
    c.hotkeyReleased(at: 12.0)
    #expect(audio.stopCount == 1)                    // phase 已 idle → hotkeyReleased 不再 endListening
}

@MainActor
@Test func transcribingEventPresentsTranscribingHUD() async {
    let polisher = GatedIntentService()
    let (c, _, _, _, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.transcribing, at: 11.0)
    #expect(hud.states.last == .transcribing)
    #expect(c.phase != .idle)                        // 只是顯示狀態，不動 session
}

@MainActor
@Test func loadingModelEventPresentsLoadingModelHUD() async {
    let polisher = GatedIntentService()
    let (c, _, _, _, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.loadingModel, at: 11.0)
    #expect(hud.states.last == .loadingModel)        // 首次載入很久，要與「辨識中…」分得開
    #expect(c.phase != .idle)                        // 同樣只是顯示狀態，不動 session
}

/// **載入逾時要把「載入模型中…」從 HUD 上換掉。**
///
/// 這條來自實機驗收（2026-08-23）：使用者回報「按了熱鍵，5 秒後 HUD 還是卡在載入模型中」。
/// 引擎端的有界等待有測試守著（`WhisperKitEngineTests.dictationGivesUpWhenModelLoadExceedsTheLimit`），
/// 但「引擎吐了 .failed 之後 HUD 到底變成什麼」一直沒有測試——而 `.loadingModel` 在
/// `HUDWindowController` 裡是**持久狀態**（不像 notice 會自動淡掉），少了這一步就會真的卡住。
@MainActor
@Test func loadTimeoutReplacesTheLoadingModelHUD() async {
    let polisher = GatedIntentService()
    let (c, _, _, _, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.loadingModel, at: 10.5)
    #expect(hud.states.last == .loadingModel)

    c.handleTranscript(.failed(reason: "模型仍在載入（已等 5 秒），這次聽寫取消。"), at: 15.5)
    guard case .notice(let message)? = hud.states.last else {
        Issue.record("預期以 notice 取代「載入模型中…」，實得 \(String(describing: hud.states.last))")
        return
    }
    #expect(message.contains("仍在載入"), "訊息要說清楚是還在載入，不是辨識失敗：\(message)")
    #expect(c.phase == .idle, "這次聽寫已放棄，相位要回 idle")
}

@MainActor
@Test func streamEndAfterFailedIsIgnored() async {
    // failed 已封存 → phase idle → 隨後的 asrStreamEnded 被相位守衛冪等忽略、不進 lingering
    let polisher = GatedIntentService()
    let (c, _, _, _, _, hud) = makeController(polisher: polisher)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.1)
    c.handleTranscript(.failed(reason: "逾時 120 秒"), at: 11.0)
    c.asrStreamEnded(at: 11.1)
    #expect(!hud.states.contains(.lingering))
    #expect(c.phase == .idle)
}

@MainActor
@Test(arguments: [false, true]) func frozenFinalizedRescuesToClipboardWithoutInsertingIntoFocusedApp(earlierRescueInClipboard: Bool) async {
    // 合併阻擋級回歸（獨立 code review HIGH finding）：Whisper 遠端批次上傳的 .finishing 窗口長達 timeout，
    // 期間切 App 觸發 freeze（freeze 不改 internalPhase），稍後到達的 .finalized 先前會 insertFinalized
    // 把整段辨識打進「目前聚焦的別 App」。raw 插入路徑須守 !ledger.frozen，比照其他每條落地路徑。
    let polisher = GatedIntentService()
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, audio, _, key, _, hud) = makeController(polisher: polisher, clipboard: spy)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.5)                          // 非 tap（>0.3s）→ endListening → phase .finishing
    #expect(c.phase == .idle)                           // .finishing 對外等同 idle
    #expect(audio.stopCount == 1)
    c.userActivityDetected(at: 11.0)                    // 上傳中切 App／點別欄位 → freeze()
    #expect(c.ledger.frozen)
    c.handleTranscript(.finalized("整段遠端辨識結果"), at: 11.5)   // 遲到的批次結果

    #expect(key.ops.isEmpty)                            // 核心：不得合成鍵入／貼上到聚焦的別 App
    #expect(spy.texts == ["整段遠端辨識結果"])           // 不讓使用者白說話：改走剪貼簿急救
    #expect(hud.states.last == .notice(rescueNotice("已凍結，內容已入剪貼簿", earlierRescueInClipboard)))
    #expect(hud.rescueNotices == [rescueNotice("已凍結，內容已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")

    // 不特別 hardReset：segmenter 殘留交由下游守衛統一處理——隨後的 asrStreamEnded 先 flush 出這句
    // 進 LLM，但 frozen 使 asrStreamEnded 立即封存（isActive→false），dispatch 被相位守衛丟棄。
    // 結果一致：不重複上屏、不重複急救。
    c.asrStreamEnded(at: 11.6)
    await c.lastIntentTask?.value
    #expect(key.ops.isEmpty)                            // 仍未上屏
    #expect(spy.texts == ["整段遠端辨識結果"])           // 未重複急救
    #expect(c.phase == .idle)                           // frozen → asrStreamEnded 封存
}

// MARK: - 沒偵測到語音的回饋（issue #18）

/// 聽寫進行中收到示警 → HUD 立刻換狀態，使用者第三秒就知道要靠近麥克風，
/// 不必講完整段才發現什麼都沒發生。
@MainActor
@Test func noSpeechWarningSwitchesHUDWhileListening() {
    let (c, _, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.noSpeechDetected, at: 13.0)
    #expect(hud.states.last == .noSpeechDetected(mode: .hold))
}

/// **這條是防 #14 迴歸的關鍵。**
/// 斷句器對任何辨識事件都會重置靜音計時。示警事件若進了斷句器，靜音間隔就永遠不會到期、
/// 話語永不閉合——整個串流改造歸零。判別方式：示警之後把靜音走完，先前的定稿仍須閉合成話語。
@MainActor
@Test func noSpeechWarningDoesNotResetTheSegmenter() {
    let (c, _, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("今天天氣不錯"), at: 10.5)
    // 時間刻意挑在判別窗上：quietGap 是 1.5 秒。
    // 沒重置 → 12.0 距 10.5 剛好 1.5 秒，話語閉合；
    // 被重置 → 12.0 距 11.9 只有 0.1 秒，話語不會閉合。差別看得出來。
    c.handleTranscript(.noSpeechDetected, at: 11.9)
    c.tick(at: 12.0)
    #expect(c.pendingIntents == 1, "示警事件重置了斷句器的靜音計時——話語沒有閉合")
}

/// 收尾時若整段都沒偵測到語音，發 notice 取代延續窗。
/// 取代而非疊加：沒偵測到語音就沒有東西可修正，延續窗本來就沒意義；
/// 而且這樣 notice 不會被 lingering 蓋掉（M8 code review 第 4 個 finding 的坑）。
@MainActor
@Test func silentSessionEndsWithNoticeInsteadOfLingering() {
    let (c, _, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.noSpeechDetected, at: 13.0)
    c.hotkeyReleased(at: 14.0)
    c.asrStreamEnded(at: 14.1)
    #expect(hud.states.last == .notice(DictationController.noSpeechNotice))
    #expect(!hud.states.contains(.lingering), "延續窗不該出現——沒有東西可修正")
}

/// 示警之後使用者才開始講話：文字產出即為解除訊號，收尾不得再唸他。
@MainActor
@Test func warningIsReleasedOnceTextIsProduced() {
    let (c, _, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.noSpeechDetected, at: 13.0)
    c.handleTranscript(.finalized("後來我開口了"), at: 14.0)
    c.hotkeyReleased(at: 16.0)
    c.asrStreamEnded(at: 16.1)
    #expect(!hud.states.contains(.notice(DictationController.noSpeechNotice)),
            "使用者後來有講話，不該還在唸他沒偵測到語音")
}

/// **HUD 也必須跟著解除，不只是 notice。**
///
/// 示警之後使用者開口，文字若以**定稿**形式回來（`.finalized` 分支不碰 HUD，只有 `.volatile`
/// 會呼叫 presentListening），HUD 會整段停在橘色「沒偵測到語音」——而 notice 又因為
/// 「有產出文字」而不發。結果是畫面持續說謊到 session 結束，且沒有任何機制會糾正它。
/// 尾端補發走的也是 `.finalized`，所以這條路徑並不罕見。
@MainActor
@Test func hudRecoversFromWarningWhenTextArrivesAsFinalized() {
    let (c, _, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.noSpeechDetected, at: 13.0)
    #expect(hud.states.last == .noSpeechDetected(mode: .hold))
    c.handleTranscript(.finalized("後來我開口了"), at: 14.0)
    #expect(hud.states.last == .listening(mode: .hold, volatile: ""),
            "文字都上屏了，HUD 還停在「沒偵測到語音」——畫面在說謊")
}

/// 沒有示警在畫面上時，定稿**不得**動 HUD。
/// 少了這道守衛，每筆定稿都會把正在顯示的暫時文字清成空白——
/// 使用者會在每句話之間看到 HUD 閃一下。
@MainActor
@Test func finalizedLeavesTheVolatilePreviewAloneWhenNoWarningIsShowing() {
    let (c, _, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.volatile("今天天"), at: 10.5)
    #expect(hud.states.last == .listening(mode: .hold, volatile: "今天天"))
    c.handleTranscript(.finalized("今天天氣"), at: 10.8)
    #expect(hud.states.last == .listening(mode: .hold, volatile: "今天天"),
            "定稿把正在顯示的暫時文字清掉了——HUD 會在每句話之間閃一下空白")
}

/// raw 插入失敗必須把整句救進剪貼簿（issue #37 調查時發現的獨立缺陷，M8 LOW follow-up）。
///
/// `DictationController` 每一條「內容已產生卻落不了地」的路徑都有 `clipboardRescue`
/// （凍結、世代過期的緩衝句、緩衝句凍結／插入失敗、degraded…），唯獨 raw 定稿的插入失敗
/// 只提示「插入失敗」就把整句丟掉——使用者說了一整句話，什麼都沒留下。
///
/// 失敗要造兩次：`InsertionCoordinator.insertWithFallback` 會在 primary 失敗後**全量重送**給
/// secondary（`InsertionCoordinator.swift:286-296`），兩個 inserter 在 `makeStatefulController`
/// 裡是同一個 env，所以 `failInsertsRemaining = 2` 才會真的拋到 controller 的 catch。
///
/// 欄位狀態與剪貼簿內容一致：`insertFinalized` 是 `try insertWithFallback(text)` 成功才更新鏡像
/// （`InsertionCoordinator.swift:104-110`），拋錯＝帳面乾淨、一個字都沒進欄位。
///
/// 注意本測試停在 `handleTranscript` 之後，**沒有**呼叫 `asrStreamEnded`，所以才看得到
/// `hud.states.last`；而且**不包 `HUDArbiter`**，FakeHUD 看的是 controller 的原始輸出。
/// 真實 hold 流程走完 stream-end 後，controller 會緊接著送 `.lingering`（`asrStreamEnded`）或
/// `.hidden`（`archiveSession`）。本測試釘的是「有以救援提示發出正確文案」；「使用者最終看得到」
/// 由 arbiter 的最短顯示保證負責，端到端時序見 `RescueNoticeDwellTests`（issue #61）。
@MainActor
@Test(arguments: [false, true]) func rawFinalizedInsertFailureRescuesWholeUtteranceToClipboard(earlierRescueInClipboard: Bool) {
    let env = StatefulFieldEnvironment()
    env.addField("A", text: "PREVIOUS")
    env.failInsertsRemaining = 2                    // keystroke 與 paste 都失敗
    let spy = ClipboardSpy(earlierRescueInClipboard: earlierRescueInClipboard)
    let (c, _, hud) = makeStatefulController(env: env, clipboard: spy)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("使用者說了一整句話"), at: 10.5)

    #expect(env.text(in: "A") == "PREVIOUS", "插入失敗＝一個字都沒進欄位")
    #expect(spy.texts == ["使用者說了一整句話"], "不讓使用者白說話：整句救進剪貼簿")
    #expect(hud.states.last == .notice(rescueNotice("插入失敗，內容已入剪貼簿", earlierRescueInClipboard)), "文案須與緩衝句插入失敗那條逐字一致")
    #expect(hud.rescueNotices == [rescueNotice("插入失敗，內容已入剪貼簿", earlierRescueInClipboard)], "#61：救援出口走 presentRescueNotice")
}

// MARK: - 剪貼簿救援的 round token（issue #42／PR #56 review 修訂）
//
// Core 給 App 端的每筆救援都帶一個 round：ClipboardChannel 只把同一輪的救援串接成一份可貼上的文字，
// 跨輪一律覆寫。一輪＝一次聽寫 session（`ledger.generation`），因為 Cmd+V 不推進 changeCount，
// 剪貼簿自己分不出「使用者已經把上一段取走、這是新的一段話」。

/// 同一 session 的多段救援必須同輪——不同輪會在剪貼簿端變成互相覆寫，
/// 一段話拆成三句就只剩最後一句（正是 #42 要修的那個退步）。
@MainActor
@Test func rescuesWithinOneSessionCarryTheSameRound() {
    let spy = ClipboardSpy()
    let (c, _, _, key, _, _) = makeController(clipboard: spy)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.5)                      // 非 tap → .finishing（批次上傳窗）
    c.userActivityDetected(at: 11.0)                // 上傳中切 App → freeze
    c.handleTranscript(.finalized("第一句"), at: 11.5)
    c.handleTranscript(.finalized("第二句"), at: 12.0)
    #expect(key.ops.isEmpty)                        // 凍結後不得上屏
    #expect(spy.texts == ["第一句", "第二句"])
    #expect(spy.rounds.count == 2 && spy.rounds.first == spy.rounds.last,
            "同一 session 的救援必須同輪；實際 \(spy.rounds)")
    #expect(spy.rounds.first == c.ledger.generation)
}

/// 跨 session 必須換輪：使用者已經把上一段取走（Cmd+V 看不見），新 session 的救援不得黏在它後面。
@MainActor
@Test func rescuesFromDifferentSessionsCarryDifferentRounds() {
    let spy = ClipboardSpy()
    let (c, _, _, _, _, _) = makeController(clipboard: spy)
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 10.5)
    c.userActivityDetected(at: 11.0)                // freeze
    c.handleTranscript(.finalized("第一段"), at: 11.5)
    c.asrStreamEnded(at: 11.6)                      // frozen → 封存
    #expect(!c.ledger.isActive)
    c.hotkeyPressed(at: 20.0)                       // 新 session：generation 跳號
    c.hotkeyReleased(at: 20.5)
    c.userActivityDetected(at: 21.0)                // 再次 freeze
    c.handleTranscript(.finalized("第二段"), at: 21.5)
    #expect(spy.texts == ["第一段", "第二段"])
    #expect(spy.rounds.count == 2 && spy.rounds.first != spy.rounds.last,
            "跨 session 必須換輪，否則新段落會黏在上一段後面；實際 \(spy.rounds)")
}

/// `dispatch` 的世代過期分支救的是**舊 session** 的緩衝句：round 必須是那個舊世代，
/// 不是「當下」的 `ledger.generation`——使用者此刻可能已經開了新 session。
/// 時序：選取即目標→說指令→放開→延續窗→點別處（立即封存）→**再按熱鍵開新 session**→舊 LLM 此刻才回來。
@MainActor
@Test func expiredGenerationBufferedRescueCarriesTheOldSessionRound() async {
    let intent = GatedIntentService()
    intent.gatedRaws = ["改正式一點"]
    intent.outcomeByRaw = ["改正式一點": .editedSession("正式版")]
    let reader = FakeFieldReader()
    reader.context = selectionField("原文字", location: 4)
    let spy = ClipboardSpy()
    let (c, _, asr, key, _, _) = makeController(polisher: intent, rangeReplacer: FakeRangeReplacer(),
                                                clipboard: spy, fieldReader: reader)
    c.hotkeyPressed(at: 10.0)
    c.handleTranscript(.finalized("改正式一點"), at: 10.5)
    c.hotkeyReleased(at: 11.0)                      // 長按放開 → 排空
    asr.continuation?.finish()
    c.asrStreamEnded(at: 11.1)                      // 排空結束 → 延續窗（LLM 在途）
    let oldGeneration = c.ledger.generation
    c.userActivityDetected(at: 11.5)                // 延續窗點別處 ＝ 立即封存
    c.hotkeyPressed(at: 20.0)                       // 使用者已開新 session
    #expect(c.ledger.generation != oldGeneration, "前提：新 session 已把世代推進")
    intent.release()                                // 舊 session 的 LLM 結果此刻才回來
    await c.lastIntentTask?.value
    #expect(spy.texts == ["正式版"])
    #expect(key.ops.isEmpty)
    #expect(spy.rounds == [oldGeneration],
            "舊 session 的內容不得算進新 session 那一輪；實際 \(spy.rounds)，舊世代 \(oldGeneration)")
}

// MARK: - 錄音中串流自己結束時停掉麥克風（輸入裝置 spec §5.1）

/// 麥克風斷線、收音 watchdog、辨識引擎自行結束，串流都會在 `.listening` 時自己結束。
/// 熱鍵路徑上沒有人會替收音元件呼叫 stop()；不停的話，延續窗期間麥克風仍開著。
@MainActor
@Test func streamEndingWhileListeningStopsTheMicrophone() throws {
    let (c, audio, _, _, _, hud) = makeController()
    c.hotkeyPressed(at: 10.0)
    try #require(c.phase == .listening(.hold))
    try #require(audio.stopCount == 0)

    c.asrStreamEnded(at: 10.5)

    #expect(audio.stopCount == 1)
    #expect(c.phase == .idle, "公開的 phase 把延續窗也算成 idle")
    #expect(hud.states.last == .lingering, "帳本 active、沒有示警：照既有流程進延續窗")
}

/// 排隊中結束的是**上一段**的串流；還在錄的是排隊的這一段，不能停（issue #85）。
@MainActor
@Test func streamEndingWhileQueuedDoesNotStopTheQueuedCapture() throws {
    let (c, audio, _, _, _, _) = makeController()
    c.hotkeyPressed(at: 10.0)
    c.hotkeyReleased(at: 11.0)                  // 放開 → 排空（停一次麥克風）
    c.hotkeyPressed(at: 11.5)                   // 排空中按下 → 排隊錄音
    try #require(audio.stopCount == 1)
    try #require(audio.startCount == 2)

    c.asrStreamEnded(at: 12.0)                  // 上一段的串流結束 → 接手

    #expect(audio.stopCount == 1, "排隊的錄音還在收，不能被停掉")
}
