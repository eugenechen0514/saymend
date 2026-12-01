import AVFoundation
import Foundation
import Testing
@testable import SaymendCore

/// 本檔專用的 URLProtocol stub（不與其他檔共用：不同 suite 平行執行，共用 static handler 會互相覆寫）。
final class SpeechStubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(request.httpBody ?? request.httpBodyStream.map { s in
            s.open(); defer { s.close() }
            var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable {
                let n = s.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                d.append(buf, count: n)
            }
            return d
        } ?? Data())
        do {
            guard let handler = Self.handler else { throw URLError(.unknown) }
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}

    static func reset(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> URLSession {
        self.handler = handler
        requests = []
        bodies = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SpeechStubURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    static func response(_ url: URL?, status: Int = 200, type: String = "application/json") -> HTTPURLResponse {
        HTTPURLResponse(url: url ?? URL(string: "https://stub.test")!, statusCode: status, httpVersion: nil,
                        headerFields: ["Content-Type": type])!
    }

    static func lastJSON() throws -> [String: Any] {
        let body = try #require(bodies.last)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}

@Suite(.serialized)
struct SpeechProviderTests {
    private static let audio = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0xff])

    private func miniMax(_ config: MiniMaxSpeechConfig = MiniMaxSpeechConfig(apiKey: "mm-key"),
                         handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> MiniMaxSpeechProvider {
        MiniMaxSpeechProvider(config: config, timeout: 12, session: SpeechStubURLProtocol.reset(handler))
    }

    private static func miniMaxBody(audioHex: String? = "494433040" + "0ff", code: Int = 0, message: String = "success") -> Data {
        var object: [String: Any] = ["base_resp": ["status_code": code, "status_msg": message]]
        if let audioHex { object["data"] = ["audio": audioHex, "status": 2] }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - MiniMax

    @Test func miniMaxSendsTheDocumentedRequest() async throws {
        let p = miniMax(MiniMaxSpeechConfig(host: "https://api-uw.minimax.io/", apiKey: " mm-key ", model: "speech-2.8-hd",
                                            voiceID: "English_Graceful_Lady", speed: 1.3)) { req in
            (SpeechStubURLProtocol.response(req.url), Self.miniMaxBody())
        }
        let data = try await p.synthesize("你好")
        #expect(data == Self.audio)
        let req = try #require(SpeechStubURLProtocol.requests.last)
        #expect(req.url?.absoluteString == "https://api-uw.minimax.io/v1/t2a_v2")
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer mm-key")
        #expect(req.timeoutInterval == 12)
        let body = try SpeechStubURLProtocol.lastJSON()
        #expect(body["model"] as? String == "speech-2.8-hd")
        #expect(body["text"] as? String == "你好")
        #expect(body["stream"] as? Bool == false)
        #expect(body["output_format"] as? String == "hex")
        let voice = try #require(body["voice_setting"] as? [String: Any])
        #expect(voice["voice_id"] as? String == "English_Graceful_Lady")
        #expect(voice["speed"] as? Double == 1.3)
        let audio = try #require(body["audio_setting"] as? [String: Any])
        #expect(audio["format"] as? String == "mp3")
    }

    @Test func miniMaxBaseRespErrorsBecomeReadableMessages() async throws {
        let p = miniMax { req in (SpeechStubURLProtocol.response(req.url), Self.miniMaxBody(audioHex: nil, code: 1008, message: "insufficient balance")) }
        await #expect(throws: SpeechError.api(code: 1008, message: "MiniMax：餘額不足：insufficient balance")) {
            try await p.synthesize("你好")
        }
    }

    @Test func miniMaxHTTPErrorsCarryTheServiceMessage() async throws {
        let p = miniMax { req in (SpeechStubURLProtocol.response(req.url, status: 401), Self.miniMaxBody(audioHex: nil, code: 1004, message: "")) }
        await #expect(throws: SpeechError.http(status: 401, message: "MiniMax：API key 無效")) {
            try await p.synthesize("你好")
        }
    }

    @Test func miniMaxRejectsBadAudio() async throws {
        let p = miniMax { req in (SpeechStubURLProtocol.response(req.url), Self.miniMaxBody(audioHex: "zz")) }
        await #expect(throws: SpeechError.badAudio("音訊不是合法的 hex")) { try await p.synthesize("你好") }
        let q = miniMax { req in (SpeechStubURLProtocol.response(req.url), Self.miniMaxBody(audioHex: nil)) }
        await #expect(throws: SpeechError.badAudio("回應裡沒有音訊")) { try await q.synthesize("你好") }
    }

    @Test func miniMaxWithoutAKeyNeverSendsARequest() async throws {
        let p = miniMax(MiniMaxSpeechConfig(apiKey: "  ")) { req in (SpeechStubURLProtocol.response(req.url), Self.miniMaxBody()) }
        await #expect(throws: SpeechError.notConfigured("MiniMax 還沒填 API key")) { try await p.synthesize("你好") }
        #expect(SpeechStubURLProtocol.requests.isEmpty)
        let bad = miniMax(MiniMaxSpeechConfig(host: "ftp://x", apiKey: "k")) { req in (SpeechStubURLProtocol.response(req.url), Self.miniMaxBody()) }
        await #expect(throws: SpeechError.notConfigured("MiniMax 的 host 不是合法的 http(s) 網址")) { try await bad.synthesize("你好") }
    }

    @Test func miniMaxTimeoutIsReportedAsTimeout() async throws {
        let p = miniMax { _ in throw URLError(.timedOut) }
        await #expect(throws: SpeechError.timedOut) { try await p.synthesize("你好") }
    }

    @Test func miniMaxVoiceListCoversEveryCategory() async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "system_voice": [["voice_id": "English_Graceful_Lady", "voice_name": "Graceful Lady"],
                             ["voice_id": "Chinese (Mandarin)_News_Anchor", "voice_name": "News Anchor"]],
            "voice_cloning": [["voice_id": "my-clone"]],
            "voice_generation": [],
            "base_resp": ["status_code": 0, "status_msg": "success"],
        ])
        let session = SpeechStubURLProtocol.reset { req in (SpeechStubURLProtocol.response(req.url), body) }
        let voices = try await MiniMaxVoiceCatalog.fetch(config: MiniMaxSpeechConfig(apiKey: "k"), session: session)
        #expect(voices.map(\.id) == ["English_Graceful_Lady", "Chinese (Mandarin)_News_Anchor", "my-clone"])
        #expect(voices[0].label == "Graceful Lady（English_Graceful_Lady）")
        #expect(voices[2].label == "my-clone")
        #expect(SpeechStubURLProtocol.requests.last?.url?.absoluteString == "https://api.minimax.io/v1/get_voice")
        #expect(try SpeechStubURLProtocol.lastJSON()["voice_type"] as? String == "all")
    }

    // MARK: - OpenAI compatible

    private func openAI(_ config: OpenAISpeechConfig,
                        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> OpenAICompatSpeechProvider {
        OpenAICompatSpeechProvider(config: config, timeout: 9, session: SpeechStubURLProtocol.reset(handler))
    }

    @Test func openAISendsOnlyTheFieldsThatDifferFromDefaults() async throws {
        let p = openAI(OpenAISpeechConfig(baseURL: "https://openrouter.ai/api/v1", apiKey: "or-key",
                                          model: "openai/gpt-4o-mini-tts", voice: "alloy")) { req in
            (SpeechStubURLProtocol.response(req.url, type: "audio/mpeg"), Self.audio)
        }
        #expect(try await p.synthesize("hello") == Self.audio)
        let req = try #require(SpeechStubURLProtocol.requests.last)
        #expect(req.url?.absoluteString == "https://openrouter.ai/api/v1/audio/speech")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer or-key")
        let body = try SpeechStubURLProtocol.lastJSON()
        #expect(body["model"] as? String == "openai/gpt-4o-mini-tts")
        #expect(body["input"] as? String == "hello")
        #expect(body["voice"] as? String == "alloy")
        #expect(body["response_format"] as? String == "mp3")
        #expect(body["speed"] == nil, "1.0 是預設值，不送")
        #expect(body["instructions"] == nil, "沒填就不送")
    }

    @Test func openAISendsSpeedAndInstructionsWhenSet() async throws {
        let p = openAI(OpenAISpeechConfig(baseURL: "http://localhost:8880/v1", apiKey: nil, model: "kokoro",
                                          voice: "af_bella", speed: 1.5, instructions: " 溫柔一點 ")) { req in
            (SpeechStubURLProtocol.response(req.url, type: "audio/mpeg"), Self.audio)
        }
        _ = try await p.synthesize("hello")
        let req = try #require(SpeechStubURLProtocol.requests.last)
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil, "本地端點可以不用 key")
        let body = try SpeechStubURLProtocol.lastJSON()
        #expect(body["speed"] as? Double == 1.5)
        #expect(body["instructions"] as? String == "溫柔一點")
    }

    @Test func openAIErrorsCarryTheServiceMessage() async throws {
        let error = try JSONSerialization.data(withJSONObject: ["error": ["message": "model not found"]])
        let p = openAI(OpenAISpeechConfig(apiKey: "k")) { req in (SpeechStubURLProtocol.response(req.url, status: 400), error) }
        await #expect(throws: SpeechError.http(status: 400, message: "model not found")) { try await p.synthesize("hi") }
        // 200＋JSON：不是音訊
        let q = openAI(OpenAISpeechConfig(apiKey: "k")) { req in (SpeechStubURLProtocol.response(req.url), error) }
        await #expect(throws: SpeechError.badAudio("model not found")) { try await q.synthesize("hi") }
    }

    @Test func openAIRequiresAValidConfiguration() async throws {
        let p = openAI(OpenAISpeechConfig(baseURL: "not a url", apiKey: "k")) { req in (SpeechStubURLProtocol.response(req.url), Self.audio) }
        await #expect(throws: SpeechError.notConfigured("OpenAI compatible 的 base URL 不是合法的 http(s) 網址")) {
            try await p.synthesize("hi")
        }
        let q = openAI(OpenAISpeechConfig(apiKey: "k", voice: " ")) { req in (SpeechStubURLProtocol.response(req.url), Self.audio) }
        await #expect(throws: SpeechError.notConfigured("OpenAI compatible 還沒填語音")) { try await q.synthesize("hi") }
        #expect(SpeechStubURLProtocol.requests.isEmpty)
    }

    /// OpenRouter 上的 Gemini TTS 只給 pcm／wav：第一次改要 wav，之後這個模型直接要 wav
    @Test func openAIFallsBackToWavWhenTheModelRejectsMP3() async throws {
        let wav = Data("RIFF\0\0\0\0WAVEfmt ".utf8)
        let rejection = try JSONSerialization.data(withJSONObject: ["error": [
            "message": "response_format \"mp3\" is not supported by this provider. Supported: pcm, wav.", "code": 400]])
        let config = OpenAISpeechConfig(baseURL: "https://openrouter.ai/api/v1", apiKey: "k",
                                        model: "google/gemini-tts-\(UUID().uuidString)", voice: "Kore")
        let p = openAI(config) { req in
            let body = try JSONSerialization.jsonObject(with: SpeechStubURLProtocol.bodies.last ?? Data()) as? [String: Any]
            if body?["response_format"] as? String == "mp3" {
                return (SpeechStubURLProtocol.response(req.url, status: 400), rejection)
            }
            return (SpeechStubURLProtocol.response(req.url, type: "audio/wav"), wav)
        }
        #expect(try await p.synthesize("你好") == wav)
        #expect(SpeechStubURLProtocol.requests.count == 2)
        #expect(try SpeechStubURLProtocol.lastJSON()["response_format"] as? String == "wav")
        _ = try await p.synthesize("再一次")
        #expect(SpeechStubURLProtocol.requests.count == 3, "記住了：第二次直接要 wav")
        // 其他 400 不重試
        let q = openAI(OpenAISpeechConfig(apiKey: "k", model: "m-\(UUID().uuidString)")) { req in
            (SpeechStubURLProtocol.response(req.url, status: 400),
             try JSONSerialization.data(withJSONObject: ["error": ["message": "Unknown voice \"alloy\"."]]))
        }
        await #expect(throws: SpeechError.http(status: 400, message: "Unknown voice \"alloy\".")) { try await q.synthesize("hi") }
        #expect(SpeechStubURLProtocol.requests.count == 1)
    }

    @Test func modelCatalogKeepsSpeechModelsAndTheirVoices() async throws {
        let openRouter = try JSONSerialization.data(withJSONObject: ["data": [
            ["id": "qwen/qwen3-tts-1.7b", "architecture": ["output_modalities": ["speech"]],
             "supported_voices": ["aiden", "serena"]],
            ["id": "openai/gpt-4o", "architecture": ["output_modalities": ["text"]]],
            ["id": "google/gemini-2.5-flash-tts", "architecture": ["output_modalities": ["speech"]],
             "supported_voices": ["Kore"]],
        ]])
        let session = SpeechStubURLProtocol.reset { req in (SpeechStubURLProtocol.response(req.url), openRouter) }
        let models = try await OpenAISpeechModelCatalog.fetch(
            config: OpenAISpeechConfig(baseURL: "https://openrouter.ai/api/v1", apiKey: "or"), session: session)
        #expect(models == [SpeechModelInfo(id: "google/gemini-2.5-flash-tts", voices: ["Kore"]),
                           SpeechModelInfo(id: "qwen/qwen3-tts-1.7b", voices: ["aiden", "serena"])])
        let req = try #require(SpeechStubURLProtocol.requests.last)
        #expect(req.url?.absoluteString == "https://openrouter.ai/api/v1/models?output_modalities=speech")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer or")

        // OpenAI 的 /models 不分輸出：只留名稱含 tts／speech 的
        let openAI = try JSONSerialization.data(withJSONObject: ["data": [
            ["id": "gpt-4o"], ["id": "gpt-4o-mini-tts"], ["id": "tts-1"], ["id": "whisper-1"]]])
        #expect(try OpenAISpeechModelCatalog.parse(openAI).map(\.id) == ["gpt-4o-mini-tts", "tts-1"])
        // 篩完是空的就全列
        let other = try JSONSerialization.data(withJSONObject: ["data": [["id": "kokoro"], ["id": "piper"]]])
        #expect(try OpenAISpeechModelCatalog.parse(other).map(\.id) == ["kokoro", "piper"])
    }

    @Test func audioFormatIsSniffedFromTheHeader() {
        #expect(AudioFormatSniffer.fileType(of: Data("RIFF\u{0}\u{0}\u{0}\u{0}WAVEfmt ".utf8)) == .wav)
        #expect(AudioFormatSniffer.fileType(of: Data([0x49, 0x44, 0x33, 0x04])) == .mp3)
        #expect(AudioFormatSniffer.fileType(of: Data([0xFF, 0xF3, 0x44, 0xC4])) == .mp3)
        #expect(AudioFormatSniffer.fileType(of: Data([0x00, 0x01])) == nil)
    }

    // MARK: - 雜項

    @Test func hexDecoding() {
        #expect(Data(hexString: "00ffAb") == Data([0x00, 0xff, 0xab]))
        #expect(Data(hexString: "abc") == nil)
        #expect(Data(hexString: "zz") == nil)
        #expect(Data(hexString: "") == Data())
    }
}
