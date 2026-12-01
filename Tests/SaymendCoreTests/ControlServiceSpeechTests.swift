import Foundation
import SaymendControl
import Testing
@testable import SaymendCore

/// 假的朗讀服務：記下請求；`hold` 時一直唸到被取消（驗斷線會停止朗讀）。
final class FakeSpeech: SpeechSpeaking, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [SpeakRequest] = []
    private var _cancelled = 0
    var hold = false
    var outcome = SpeakOutcome(provider: .minimax)
    var error: Error?
    var requests: [SpeakRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    var cancelled: Int { lock.lock(); defer { lock.unlock() }; return _cancelled }

    func speak(_ request: SpeakRequest) async throws -> SpeakOutcome {
        lock.lock(); _requests.append(request); lock.unlock()
        if hold {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            lock.lock(); _cancelled += 1; lock.unlock()
            throw CancellationError()
        }
        if let error { throw error }
        return outcome
    }
}

@MainActor
@Suite struct ControlServiceSpeechTests {
    private func makeService(speech: FakeSpeech?) -> ControlService {
        ControlService(cli: makeCLI().c, hotkeyActivity: { .idle }, modelReady: { true }, appVersion: "0.1.0",
                       speech: speech)
    }

    private func waitForClose(_ peer: FakePeer) async {
        let deadline = Date().addingTimeInterval(3)
        while peer.closeCount == 0, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func sayRepliesSpokenAndAllowsFallback() async {
        let speech = FakeSpeech()
        speech.outcome = SpeakOutcome(provider: .minimax, fallbackReason: "MiniMax：逾時")
        let service = makeService(speech: speech)
        let peer = FakePeer()
        service.handle(.say(text: "你好", voice: "Meijia"), peer: peer)
        await waitForClose(peer)
        #expect(peer.sent == [.spoken(provider: "minimax", fallback: "MiniMax：逾時")])
        #expect(peer.closeCount == 1)
        #expect(speech.requests == [SpeakRequest(text: "你好", requestedVoice: "Meijia", allowFallback: true)])
    }

    @Test func failureIsAGeneralError() async {
        let speech = FakeSpeech()
        speech.error = SpeechError.sayFailed(status: 1, message: "Voice `X' not found.")
        let service = makeService(speech: speech)
        let peer = FakePeer()
        service.handle(.say(text: "你好", voice: "X"), peer: peer)
        await waitForClose(peer)
        #expect(peer.sent == [.error(code: .general, message: "朗讀失敗：say 失敗：Voice `X' not found.")])
    }

    @Test func disconnectStopsSpeakingAndSendsNothing() async {
        let speech = FakeSpeech()
        speech.hold = true
        let service = makeService(speech: speech)
        let peer = FakePeer()
        service.handle(.say(text: "很長的一段話", voice: nil), peer: peer)
        let deadline = Date().addingTimeInterval(3)
        while speech.requests.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        service.peerClosed(peer)   // CLI 被 kill
        while speech.cancelled == 0, Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(speech.cancelled == 1)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(peer.sent.isEmpty, "沒有人要聽結果")
    }

    @Test func sayIsNotBlockedByDictation() async {
        let speech = FakeSpeech()
        let cli = makeCLI()
        let service = ControlService(cli: cli.c, hotkeyActivity: { .recording }, modelReady: { true },
                                     appVersion: "0.1.0", speech: speech)
        let peer = FakePeer()
        service.handle(.say(text: "嗨", voice: nil), peer: peer)
        await waitForClose(peer)
        #expect(peer.sent == [.spoken(provider: "minimax", fallback: nil)], "朗讀與聽寫無關，不互斥")
    }

    @Test func appWithoutSpeechSaysSo() {
        let service = makeService(speech: nil)
        let peer = FakePeer()
        service.handle(.say(text: "嗨", voice: nil), peer: peer)
        #expect(peer.sent == [.error(code: .general, message: "這個版本的 Saymend 沒有朗讀功能")])
        #expect(peer.closeCount == 1)
    }
}
