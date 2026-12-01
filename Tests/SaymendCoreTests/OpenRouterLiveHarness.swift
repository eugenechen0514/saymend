import Foundation
import Testing
@testable import SaymendCore

/// 對真的 OpenRouter 驗證朗讀的合成路徑（預設跳過）：`SAYMEND_OPENROUTER_KEY=<key>` 才執行。
/// 只合成、不播放；key 只從環境變數讀，不寫進任何檔案。
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SAYMEND_OPENROUTER_KEY"] != nil))
struct OpenRouterLiveHarness {
    private var key: String { ProcessInfo.processInfo.environment["SAYMEND_OPENROUTER_KEY"] ?? "" }

    private func config(model: String, voice: String) -> OpenAISpeechConfig {
        OpenAISpeechConfig(baseURL: "https://openrouter.ai/api/v1", apiKey: key, model: model, voice: voice)
    }

    @Test func modelCatalogListsSpeechModelsWithVoices() async throws {
        let models = try await OpenAISpeechModelCatalog.fetch(config: config(model: "", voice: ""))
        #expect(models.count > 5)
        #expect(models.contains { !$0.voices.isEmpty })
        #expect(!models.contains { $0.id == "openai/gpt-4o" })
    }

    @Test func mp3ModelReturnsMP3() async throws {
        let audio = try await OpenAICompatSpeechProvider(config: config(model: "hexgrad/kokoro-82m", voice: "af_bella"),
                                                         timeout: 60).synthesize("Hello from Saymend.")
        #expect(AudioFormatSniffer.fileType(of: audio) == .mp3)
    }

    @Test func wavOnlyModelFallsBackToWav() async throws {
        let audio = try await OpenAICompatSpeechProvider(config: config(model: "google/gemini-2.5-flash-tts", voice: "Kore"),
                                                         timeout: 60).synthesize("這是 Saymend 的朗讀測試。")
        #expect(AudioFormatSniffer.fileType(of: audio) == .wav)
    }

    @Test func wrongVoiceExplainsItself() async throws {
        await #expect(throws: SpeechError.self) {
            try await OpenAICompatSpeechProvider(config: config(model: "qwen/qwen3-tts-1.7b", voice: "alloy"),
                                                 timeout: 60).synthesize("hi")
        }
    }
}
