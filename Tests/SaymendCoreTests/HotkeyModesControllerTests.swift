import AVFoundation
import Testing
@testable import SaymendCore

/// 按住／點按兩組熱鍵在 controller 端的語意（設計 docs/superpowers/specs/2026-12-02-hotkey-modes-design.md §3）。
/// 時間判斷在 `HotkeyGestureRecognizer`；這裡只驗收到四種動作後的狀態轉移。
@MainActor
@Suite struct HotkeyModesControllerTests {

    /// 第一段說完、進入延續窗
    private func lingering(history: FakeHistory? = nil) async -> (DictationController, FakeAudio, FakeASR, FakeHUD) {
        let polisher = GatedIntentService()
        polisher.outcome = .newContent("你好。")
        let (c, audio, asr, _, _, hud) = makeController(polisher: polisher, history: history)
        c.holdBegan(at: 10.0)
        c.handleTranscript(.finalized("呃你好"), at: 10.5)
        c.holdEnded(at: 11.0)
        asr.continuation?.finish()
        c.asrStreamEnded(at: 11.2)
        await c.lastIntentTask?.value
        return (c, audio, asr, hud)
    }

    // MARK: - 按住

    @Test func holdIsPurePressToTalk() {
        let (c, audio, _, _, _, _) = makeController()
        c.holdBegan(at: 10.0)
        #expect(c.phase == .listening(.hold))
        c.holdEnded(at: 10.4)               // 時間長短不再由 controller 判斷：放開就是結束
        #expect(c.phase == .idle)
        #expect(c.isEngaged, "排空中")
        #expect(audio.stopCount == 1)
    }

    /// 誤觸：新開的 session 整個收掉，不出「沒偵測到語音」，歷史不留紀錄
    @Test func cancelledHoldWithoutTextIsDiscarded() {
        let history = FakeHistory()
        let (c, audio, asr, _, _, hud) = makeController(history: history)
        c.holdBegan(at: 10.0)
        #expect(history.sessions.count == 1)
        c.holdCancelled(at: 10.2)
        #expect(!c.isEngaged, "直接回到待機，不進排空")
        #expect(audio.stopCount == 1)
        #expect(asr.cancelCount == 1)
        #expect(!c.ledger.isActive)
        #expect(history.sessions.isEmpty)
        #expect(history.discarded.count == 1)
        #expect(history.finished.isEmpty, "丟棄的那筆不再 finishSession")
        #expect(hud.states.last == .hidden)
        #expect(!hud.states.contains { if case .notice = $0 { return true }; return false })
    }

    /// 延續窗內誤觸後，被取消的串流若還有遲到的定稿，不得寫進回到延續窗的 session
    @Test func lateEventsFromTheDiscardedStreamAreDropped() async {
        let (c, _, _, _) = await lingering()
        c.holdBegan(at: 12.0)
        let staleSession = c.sessionID
        c.holdCancelled(at: 12.1)
        c.receiveTranscript(.finalized("遲到的字"), session: staleSession, at: 12.2)
        c.receiveStreamEnd(session: staleSession, at: 12.3)
        #expect(c.isLingering)
        #expect(c.ledger.sessionText == "你好。")
    }

    /// 已經有字上屏：取消當成正常放開，字不丟
    @Test func cancelledHoldWithTextEndsNormally() {
        let history = FakeHistory()
        let (c, audio, asr, _, _, _) = makeController(history: history)
        c.holdBegan(at: 10.0)
        c.handleTranscript(.finalized("第一句"), at: 10.5)
        c.holdCancelled(at: 11.0)
        #expect(c.isEngaged, "進排空，等辨識收尾")
        #expect(audio.stopCount == 1)
        #expect(asr.cancelCount == 0)
        #expect(history.discarded.isEmpty)
        #expect(c.ledger.isActive)
    }

    /// 延續窗內誤觸：回到延續窗，剛才那段還能修正；歷史紀錄留著
    @Test func cancelledHoldDuringLingerReturnsToLinger() async {
        let history = FakeHistory()
        let (c, audio, asr, hud) = await lingering(history: history)
        #expect(c.isLingering)
        c.holdBegan(at: 12.0)
        #expect(c.phase == .listening(.hold))
        c.holdCancelled(at: 12.1)
        #expect(c.isLingering)
        #expect(c.ledger.isActive)
        #expect(c.ledger.sessionText == "你好。")
        #expect(history.discarded.isEmpty)
        #expect(audio.stopCount == 2)
        #expect(asr.cancelCount == 1)
        #expect(hud.states.last == .lingering)
        // 延續窗重新計時：從取消那一刻起 8 秒
        c.tick(at: 12.1 + DictationController.lingerWindow - 0.5)
        #expect(c.isLingering)
        c.tick(at: 12.1 + DictationController.lingerWindow + 0.1)
        #expect(!c.isLingering)
    }

    /// 排空中按下又取消：排隊的那條丟掉，回到排空
    @Test func cancelledHoldWhileQueuedDropsOnlyThatCapture() {
        let (c, audio, asr, _, _, hud) = makeController()
        c.holdBegan(at: 10.0)
        c.holdEnded(at: 11.0)               // 排空
        c.holdBegan(at: 11.5)               // 排隊錄音
        #expect(c.phase == .listening(.hold))
        c.holdCancelled(at: 11.6)
        #expect(c.phase == .idle && c.isEngaged, "仍在排空")
        #expect(audio.stopCount == 2)
        #expect(hud.states.last == .hidden)
        c.asrStreamEnded(at: 12.0)          // 排空結束：沒有排隊的錄音可接手
        #expect(asr.startCount == 1)
    }

    /// 排空中已排了一條，再按一次又取消：只丟最後那條，前一條照樣等接手
    @Test func cancelledSecondQueuedCaptureKeepsTheFirst() async throws {
        let (c, audio, asr, _, _, hud) = makeController()
        c.holdBegan(at: 10.0)
        c.holdEnded(at: 11.0)
        c.holdBegan(at: 11.5)
        audio.continuation?.yield(chunk(10))
        c.holdEnded(at: 12.5)               // 第一條錄完
        c.holdBegan(at: 13.0)
        audio.continuation?.yield(chunk(20))
        c.holdCancelled(at: 13.1)           // 第二條誤觸
        #expect(audio.stopCount == 3)
        #expect(hud.states.last == .transcribing)
        c.asrStreamEnded(at: 14.0)
        #expect(asr.startCount == 2, "第一條接手")
        let handedOver = try #require(asr.audioStreams.last)
        #expect(await frames(of: handedOver) == [10], "只有第一條的音訊交給辨識器")
    }

    private func chunk(_ frames: AVAudioFrameCount) -> AudioChunk {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        return AudioChunk(buffer: buffer)
    }

    private func frames(of stream: AsyncStream<AudioChunk>) async -> [AVAudioFrameCount] {
        var out: [AVAudioFrameCount] = []
        for await c in stream { out.append(c.buffer.frameLength) }
        return out
    }

    // MARK: - 點按

    @Test func toggleStartsLockedAndSecondToggleEnds() {
        let (c, audio, _, _, _, hud) = makeController()
        c.togglePressed(at: 10.0)
        #expect(c.phase == .listening(.locked))
        #expect(hud.states.last == .listening(mode: .locked, volatile: ""))
        c.togglePressed(at: 15.0)
        #expect(c.phase == .idle && c.isEngaged)
        #expect(audio.stopCount == 1)
    }

    /// 鎖定聽寫中按住熱鍵按下、放開、取消都不影響
    @Test func holdEventsDoNotTouchLockedDictation() {
        let (c, audio, _, _, _, _) = makeController()
        c.togglePressed(at: 10.0)
        c.holdBegan(at: 11.0)
        c.holdEnded(at: 12.0)
        c.holdCancelled(at: 12.5)
        #expect(c.phase == .listening(.locked))
        #expect(audio.stopCount == 0)
    }

    /// 點按熱鍵在按住錄音中觸發＝結束（不論哪種熱鍵開的）
    @Test func toggleEndsHoldDictation() {
        let (c, audio, _, _, _, _) = makeController()
        c.holdBegan(at: 10.0)
        c.togglePressed(at: 11.0)
        #expect(c.phase == .idle && c.isEngaged)
        #expect(audio.stopCount == 1)
        c.holdEnded(at: 12.0)               // 之後放開按住熱鍵：no-op
        #expect(audio.stopCount == 1)
    }

    /// 延續窗內點按＝同 session 續聽（鎖定）
    @Test func toggleDuringLingerResumesLocked() async {
        let (c, _, _, _) = await lingering()
        c.togglePressed(at: 12.0)
        #expect(c.phase == .listening(.locked))
        #expect(c.ledger.sessionText == "你好。")
    }

    /// 排空中點按＝排隊鎖定錄音；再點一下＝這條錄完，等接手
    @Test func toggleWhileDrainingQueuesLockedCapture() {
        let (c, audio, asr, _, _, hud) = makeController()
        c.holdBegan(at: 10.0)
        c.holdEnded(at: 11.0)
        c.togglePressed(at: 11.5)
        #expect(c.phase == .listening(.locked))
        #expect(hud.states.last == .listening(mode: .locked, volatile: ""))
        c.holdEnded(at: 12.0)               // 按住熱鍵的放開不結束鎖定的排隊錄音
        #expect(c.phase == .listening(.locked))
        c.togglePressed(at: 13.0)
        #expect(audio.stopCount == 2)
        #expect(hud.states.last == .transcribing)
        c.asrStreamEnded(at: 14.0)
        #expect(asr.startCount == 2)
    }
}
