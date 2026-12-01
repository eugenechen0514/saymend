import Darwin
import Foundation
import SaymendControl
import Testing
@testable import SaymendCore

/// 測試用的事件紀錄（合成器、播放器、系統語音都寫進同一份，才驗得出先後順序）
final class SpeechLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    var events: [String] { lock.lock(); defer { lock.unlock() }; return _events }
    func add(_ e: String) { lock.lock(); _events.append(e); lock.unlock() }
}

/// 合成器：音訊＝文字本身的 UTF-8，播放器才還原得回來。`failOn`：合成到這段文字時失敗。
struct FakeSynthesizer: SpeechSynthesizing {
    let log: SpeechLog
    var failOn: String?
    var error: SpeechError = .api(code: 1008, message: "MiniMax：餘額不足")
    func synthesize(_ text: String) async throws -> Data {
        log.add("synth:\(text)")
        if text == failOn { throw error }
        try Task.checkCancellation()
        return Data(text.utf8)
    }
}

/// 播放器：記下播了什麼。`blockUntilCancelled`：播放時一直等到被取消（驗取消）。
struct FakePlayer: AudioPlaying {
    let log: SpeechLog
    var blockUntilCancelled = false
    var failOn: String?
    /// 播到一半等這個事件出現（最多 2 秒）；等不到就記 `timeout:`——用來驗「播放時已在合成下一段」
    var awaitEvent: String?
    func play(_ audio: Data) async throws {
        let text = String(decoding: audio, as: UTF8.self)
        log.add("play:\(text)")
        if text == failOn { throw SpeechError.badAudio("解碼失敗") }
        if let awaitEvent, !log.events.contains(awaitEvent) {
            for _ in 0..<400 where !log.events.contains(awaitEvent) { try? await Task.sleep(for: .milliseconds(5)) }
            if !log.events.contains(awaitEvent) { log.add("timeout:\(awaitEvent)") }
        }
        if blockUntilCancelled {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            log.add("play-cancelled")
            throw CancellationError()
        }
        log.add("played:\(text)")
    }
}

struct FakeSystem: SystemSpeaking {
    let log: SpeechLog
    var error: SpeechError?
    func say(_ text: String, voice: String?) async throws {
        log.add("say[\(voice ?? "-")]:\(text)")
        if let error { throw error }
    }
}

final class FallbackRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _reasons: [String] = []
    var reasons: [String] { lock.lock(); defer { lock.unlock() }; return _reasons }
    func add(_ r: String) { lock.lock(); _reasons.append(r); lock.unlock() }
}

@Suite struct SpeechServiceTests {
    private func makeService(kind: TTSProviderKind = .minimax, systemVoice: String? = nil,
                             synth: FakeSynthesizer? = nil, player: FakePlayer? = nil, system: FakeSystem? = nil,
                             log: SpeechLog, fallbacks: FallbackRecorder = FallbackRecorder(),
                             firstLimit: Int = 4, limit: Int = 6) -> SpeechService {
        let synthesizer = synth ?? FakeSynthesizer(log: log)
        return SpeechService(
            configuration: { SpeechConfiguration(kind: kind, systemVoice: systemVoice) },
            makeSynthesizer: { k, _ in k.isCloud ? synthesizer : nil },
            player: player ?? FakePlayer(log: log),
            system: system ?? FakeSystem(log: log),
            onFallback: { fallbacks.add($0) },
            firstLimit: firstLimit, limit: limit)
    }

    @Test func systemVoiceUsesTheRequestedVoiceBeforeTheConfiguredOne() async throws {
        let log = SpeechLog()
        let service = makeService(kind: .system, systemVoice: "Meijia", log: log)
        let a = try await service.speak(SpeakRequest(text: "你好", requestedVoice: "Flo"))
        let b = try await service.speak(SpeakRequest(text: "再見"))
        #expect(a == SpeakOutcome(provider: .system))
        #expect(b == SpeakOutcome(provider: .system))
        #expect(log.events == ["say[Flo]:你好", "say[Meijia]:再見"])
    }

    @Test func cloudPlaysEverySegmentInOrderAndIgnoresTheMacVoice() async throws {
        let log = SpeechLog()
        let service = makeService(log: log)
        let text = "一二。三四五。六七八九。十"
        let outcome = try await service.speak(SpeakRequest(text: text, requestedVoice: "Meijia"))
        #expect(outcome == SpeakOutcome(provider: .minimax))
        let played = log.events.filter { $0.hasPrefix("played:") }.map { String($0.dropFirst("played:".count)) }
        #expect(played.joined() == text, "播出的段落接起來就是原文")
        #expect(played == SpeechTextSplitter.split(text, firstLimit: 4, limit: 6))
        #expect(!log.events.contains { $0.hasPrefix("say") }, "雲端成功時不碰系統語音，-v 也不用")
    }

    @Test func nextSegmentIsSynthesizedWhileTheCurrentOneIsPlaying() async throws {
        let log = SpeechLog()
        // 第一段播放中等第二段開始合成：沒有預取的話，第二段要等第一段播完才合成，這裡就會逾時
        let service = makeService(player: FakePlayer(log: log, awaitEvent: "synth:三四。"), log: log)
        _ = try await service.speak(SpeakRequest(text: "一二。三四。"))
        #expect(!log.events.contains { $0.hasPrefix("timeout:") }, "\(log.events)")
        #expect(log.events.filter { $0.hasPrefix("synth:") } == ["synth:一二。", "synth:三四。"], "每段只合成一次")
        #expect(log.events.filter { $0.hasPrefix("played:") } == ["played:一二。", "played:三四。"])
    }

    @Test func failureFallsBackFromTheFailedSegmentOnward() async throws {
        let log = SpeechLog()
        let fallbacks = FallbackRecorder()
        let text = "一二。三四。五六。"
        // 段落：「一二。」「三四。五六。」（第一段上限 4、之後 6）
        let service = makeService(synth: FakeSynthesizer(log: log, failOn: "三四。五六。"), log: log, fallbacks: fallbacks)
        let outcome = try await service.speak(SpeakRequest(text: text, requestedVoice: "Meijia"))
        #expect(outcome == SpeakOutcome(provider: .minimax, fallbackReason: "MiniMax：餘額不足（1008）"))
        #expect(fallbacks.reasons == ["MiniMax：餘額不足（1008）"])
        #expect(log.events.contains("played:一二。"))
        #expect(!log.events.contains("played:三四。五六。"))
        #expect(log.events.last == "say[Meijia]:三四。五六。", "已經唸過的不重唸，剩下的交給系統語音（用呼叫端的語音）")
    }

    @Test func playbackFailureAlsoFallsBack() async throws {
        let log = SpeechLog()
        let service = makeService(player: FakePlayer(log: log, failOn: "一二。"), log: log)
        let outcome = try await service.speak(SpeakRequest(text: "一二。三四。"))
        #expect(outcome.fallbackReason == "MiniMax：音訊無法播放：解碼失敗")
        #expect(log.events.last == "say[-]:一二。三四。")
    }

    @Test func previewDoesNotFallBack() async throws {
        let log = SpeechLog()
        let fallbacks = FallbackRecorder()
        let service = makeService(synth: FakeSynthesizer(log: log, failOn: "一二。"), log: log, fallbacks: fallbacks)
        await #expect(throws: SpeechError.api(code: 1008, message: "MiniMax：餘額不足")) {
            try await service.speak(SpeakRequest(text: "一二。", allowFallback: false))
        }
        #expect(!log.events.contains { $0.hasPrefix("say") })
        #expect(fallbacks.reasons.isEmpty)
    }

    @Test func fallbackThatAlsoFailsReportsBothReasons() async throws {
        let log = SpeechLog()
        let service = makeService(synth: FakeSynthesizer(log: log, failOn: "一二。"),
                                  system: FakeSystem(log: log, error: .sayFailed(status: 1, message: "Voice `X' not found.")),
                                  log: log)
        await #expect(throws: SpeechError.fallbackFailed(primary: "MiniMax：餘額不足（1008）",
                                                         fallback: "say 失敗：Voice `X' not found.")) {
            try await service.speak(SpeakRequest(text: "一二。"))
        }
    }

    @Test func cancellingStopsPlaybackAndNeverFallsBack() async throws {
        let log = SpeechLog()
        let fallbacks = FallbackRecorder()
        let service = makeService(player: FakePlayer(log: log, blockUntilCancelled: true), log: log, fallbacks: fallbacks)
        let task = Task { try await service.speak(SpeakRequest(text: "一二。三四。")) }
        for _ in 0..<200 where !log.events.contains("play:一二。") { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(log.events.contains("play-cancelled"))
        #expect(!log.events.contains { $0.hasPrefix("say") })
        #expect(!log.events.contains("play:三四。"))
        #expect(fallbacks.reasons.isEmpty)
    }

    @Test func providerOverrideWinsOverTheSetting() async throws {
        let log = SpeechLog()
        let service = makeService(kind: .system, log: log)
        let outcome = try await service.speak(SpeakRequest(text: "一二。", allowFallback: false, providerOverride: .openAICompat))
        #expect(outcome.provider == .openAICompat)
        #expect(log.events.contains("played:一二。"))
    }

    @Test func blankTextIsANoOpAndLongTextIsTruncated() async throws {
        let log = SpeechLog()
        let service = makeService(kind: .system, log: log)
        _ = try await service.speak(SpeakRequest(text: " \n\t "))
        #expect(log.events.isEmpty)
        _ = try await service.speak(SpeakRequest(text: String(repeating: "字", count: ControlSpeech.maxCharacters + 50)))
        #expect(log.events == ["say[-]:" + String(repeating: "字", count: ControlSpeech.maxCharacters)])
    }

    @Test func describeDoesNotRepeatTheProviderName() {
        #expect(SpeechService.describe(SpeechError.timedOut, provider: .openAICompat) == "OpenAI compatible：逾時")
        #expect(SpeechService.describe(SpeechError.api(code: 2054, message: "MiniMax：語音（voice_id）不存在"), provider: .minimax)
                == "MiniMax：語音（voice_id）不存在（2054）")
    }

    @Test func fallbackNoticeGateThrottlesTheSameReason() {
        var now = Date(timeIntervalSince1970: 0)
        let gate = FallbackNoticeGate(interval: 60, now: { now })
        #expect(gate.shouldNotify("A"))
        #expect(!gate.shouldNotify("A"))
        #expect(gate.shouldNotify("B"), "不同原因照常提示")
        now += 61
        #expect(gate.shouldNotify("B"))
    }
}

@Suite struct SpeechTextSplitterTests {
    private let samples = [
        "第一句話。第二句話比較長一點！第三句？\n\n最後一段沒有句號",
        "Hello world. This is 3.14 apples. Done!",
        "「引號裡的句子。」接著說。",
        String(repeating: "很長的一句話沒有任何標點", count: 30),
        "前面，有逗號，可以，在這裡，切開，比較，自然，的，地方。",
        "   ",
        "",
    ]

    @Test func segmentsConcatenateBackToTheOriginal() {
        for text in samples {
            for (first, limit) in [(4, 8), (10, 30), (120, 600)] {
                let segments = SpeechTextSplitter.split(text, firstLimit: first, limit: limit)
                #expect(segments.joined() == text, "\(text)")
            }
        }
    }

    @Test func segmentsRespectTheLimitsExceptForTrailingWhitespace() {
        for text in samples {
            let segments = SpeechTextSplitter.split(text, firstLimit: 10, limit: 30)
            for (i, s) in segments.enumerated() {
                let content = s.trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(content.count <= (i == 0 ? 10 : 30), "第 \(i) 段：\(s)")
            }
        }
    }

    @Test func sentencesEndAtTerminatorsAndKeepClosingMarks() {
        #expect(SpeechTextSplitter.sentences("「好。」然後呢？！對 ") == ["「好。」", "然後呢？！", "對 "])
        #expect(SpeechTextSplitter.sentences("Pi is 3.14 ok. Next") == ["Pi is 3.14 ok. ", "Next"])
        #expect(SpeechTextSplitter.sentences("a\n\nb") == ["a\n\n", "b"])
    }

    @Test func shortSentencesAreMergedAndTheFirstSegmentIsShort() {
        let segments = SpeechTextSplitter.split("一。二。三。四。五。六。", firstLimit: 2, limit: 6)
        #expect(segments == ["一。", "二。三。四。", "五。六。"])
    }

    @Test func longSentencesAreCutAfterASoftBreak() {
        let segments = SpeechTextSplitter.split("甲乙丙丁，戊己庚辛壬癸", firstLimit: 8, limit: 8)
        #expect(segments.first == "甲乙丙丁，")
    }

    @Test func blankTextHasNoSegments() {
        #expect(SpeechTextSplitter.split("").isEmpty)
        #expect(SpeechTextSplitter.split("  \n") == ["  \n"])
    }
}

@Suite struct SystemSayRunnerTests {
    private func fakeSay(_ script: String) throws -> (dir: String, path: String) {
        let dir = NSTemporaryDirectory() + "say-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = dir + "/say"
        try ("#!/bin/sh\n" + script.replacingOccurrences(of: "$DIR", with: dir)).write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
        return (dir, path)
    }

    @Test func textGoesThroughStdinAndTheVoiceThroughArguments() async throws {
        let (dir, path) = try fakeSay("""
            echo "$@" > "$DIR/args"
            cat > "$DIR/text"
            """)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try await SystemSayRunner(path: path).say("-f 開頭像選項", voice: "Meijia (中文（台灣）)")
        #expect(try String(contentsOfFile: dir + "/args", encoding: .utf8) == "-v Meijia (中文（台灣）)\n")
        #expect(try String(contentsOfFile: dir + "/text", encoding: .utf8) == "-f 開頭像選項")
        try await SystemSayRunner(path: path).say("x", voice: nil)
        #expect(try String(contentsOfFile: dir + "/args", encoding: .utf8) == "\n")
    }

    @Test func failureCarriesExitCodeAndStderr() async throws {
        let (dir, path) = try fakeSay("""
            cat > /dev/null
            echo "Voice \\`Nope' not found." >&2
            exit 1
            """)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        await #expect(throws: SpeechError.sayFailed(status: 1, message: "Voice `Nope' not found.")) {
            try await SystemSayRunner(path: path).say("hi", voice: "Nope")
        }
        await #expect(throws: SpeechError.self) {
            try await SystemSayRunner(path: dir + "/missing").say("hi", voice: nil)
        }
    }

    @Test func cancellingTerminatesTheProcess() async throws {
        let (dir, path) = try fakeSay("""
            trap 'echo term > "$DIR/term"; exit 143' TERM
            cat > /dev/null
            echo started > "$DIR/started"
            while true; do sleep 0.05; done
            """)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let task = Task { try await SystemSayRunner(path: path).say("很長的一段話", voice: nil) }
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: dir + "/started") {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(FileManager.default.fileExists(atPath: dir + "/term"))
    }

    @Test func voiceListParsingKeepsNamesWithSpacesAndParentheses() {
        let output = """
            Albert              en_US    # Hello! My name is Albert.
            Eddy (中文（台灣）)       zh_TW    # 你好，我叫Eddy。
            Majed               ar_001   # مرحبًا! اسمي ماجد.
            garbage line
            """
        #expect(SystemVoiceCatalog.parse(output) == [
            SystemVoice(name: "Albert", locale: "en_US"),
            SystemVoice(name: "Eddy (中文（台灣）)", locale: "zh_TW"),
            SystemVoice(name: "Majed", locale: "ar_001"),
        ])
    }
}

@Suite struct SpeechSettingsTests {
    private func makeSettings() -> (AppSettings, UserDefaults, InMemorySecretStore) {
        let suite = "speech-settings-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let secrets = InMemorySecretStore()
        return (AppSettings(defaults: defaults, secrets: secrets), defaults, secrets)
    }

    @Test func defaultsKeepTheOldBehaviour() {
        let (s, _, _) = makeSettings()
        let c = s.speechConfiguration()
        #expect(c.kind == .system, "預設仍是 macOS say")
        #expect(c.systemVoice == nil)
        #expect(c.miniMax == MiniMaxSpeechConfig(apiKey: nil))
        #expect(c.openAI == OpenAISpeechConfig(apiKey: nil))
        #expect(c.requestTimeout == 30)
    }

    @Test func valuesPersistAndKeysGoToTheSecretStore() throws {
        let (s, defaults, secrets) = makeSettings()
        s.ttsProviderKind = .minimax
        s.ttsSystemVoice = " Meijia "
        s.ttsMiniMaxAPIKey = "mm"
        s.ttsMiniMaxVoiceID = "English_Graceful_Lady"
        s.ttsMiniMaxSpeed = 1.5
        s.ttsOpenAIAPIKey = "oa"
        s.ttsOpenAIBaseURL = "https://openrouter.ai/api/v1"
        s.ttsOpenAIInstructions = "溫柔"
        s.ttsRequestTimeout = 45
        #expect(defaults.string(forKey: "ttsProviderKind") == "minimax")
        #expect(try secrets.get(forKey: AppSettings.ttsMiniMaxAPIKeyKey) == "mm")
        #expect(try secrets.get(forKey: AppSettings.ttsOpenAIAPIKeyKey) == "oa")
        #expect(defaults.dictionaryRepresentation().values.contains { ($0 as? String) == "mm" } == false, "key 不進 UserDefaults")
        let c = s.speechConfiguration()
        #expect(c.kind == .minimax)
        #expect(c.systemVoice == "Meijia")
        #expect(c.miniMax.apiKey == "mm")
        #expect(c.miniMax.voiceID == "English_Graceful_Lady")
        #expect(c.miniMax.speed == 1.5)
        #expect(c.openAI.apiKey == "oa")
        #expect(c.openAI.baseURL == "https://openrouter.ai/api/v1")
        #expect(c.openAI.instructions == "溫柔")
        #expect(c.requestTimeout == 45)
        s.ttsMiniMaxAPIKey = ""
        #expect(try secrets.get(forKey: AppSettings.ttsMiniMaxAPIKeyKey) == nil, "清空＝刪掉")
    }

    @Test func outOfRangeValuesFallBackToDefaults() {
        let (s, defaults, _) = makeSettings()
        defaults.set(9.0, forKey: "ttsMiniMaxSpeed")
        defaults.set(0.1, forKey: "ttsOpenAISpeed")
        defaults.set(999.0, forKey: "ttsRequestTimeout")
        defaults.set("bogus", forKey: "ttsProviderKind")
        #expect(s.ttsMiniMaxSpeed == 1)
        #expect(s.ttsOpenAISpeed == 1)
        #expect(s.ttsRequestTimeout == 30)
        #expect(s.ttsProviderKind == .system)
    }
}
