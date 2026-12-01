import Foundation

/// OpenAI 相容的文字轉語音：`POST {baseURL}/audio/speech`，回應本身就是音訊位元組。
/// OpenAI、OpenRouter（`https://openrouter.ai/api/v1`）等都是這個形狀。
public struct OpenAICompatSpeechProvider: SpeechSynthesizing {
    public let config: OpenAISpeechConfig
    public let timeout: TimeInterval
    private let session: URLSession

    public init(config: OpenAISpeechConfig, timeout: TimeInterval, session: URLSession = .shared) {
        self.config = config
        self.timeout = timeout
        self.session = session
    }

    public func synthesize(_ text: String) async throws -> Data {
        let format = Self.formatMemo.format(for: config)
        do {
            return try await synthesize(text, format: format)
        } catch SpeechError.http(400, let message?) where format == "mp3" && Self.rejectsMP3(message) {
            // 有些模型只給 pcm／wav（例如 OpenRouter 上的 Gemini TTS）：改要 wav，並記住這個模型，之後直接要 wav
            Self.formatMemo.remember("wav", for: config)
            return try await synthesize(text, format: "wav")
        }
    }

    private func synthesize(_ text: String, format: String) async throws -> Data {
        let request = try makeRequest(text, format: format)
        let (data, http) = try await SpeechHTTP.data(session, for: request)
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechError.http(status: http.statusCode, message: SpeechHTTP.errorMessage(from: data))
        }
        // 有些服務出錯時仍回 200＋JSON：音訊不會是 JSON，看到就當錯誤
        if let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(), type.contains("json") {
            throw SpeechError.badAudio(SpeechHTTP.errorMessage(from: data) ?? "回應是 JSON，不是音訊")
        }
        guard !data.isEmpty else { throw SpeechError.badAudio("回應裡沒有音訊") }
        return data
    }

    func makeRequest(_ text: String, format: String = "mp3") throws -> URLRequest {
        guard let base = SpeechHTTP.validURL(config.baseURL) else {
            throw SpeechError.notConfigured("OpenAI compatible 的 base URL 不是合法的 http(s) 網址")
        }
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw SpeechError.notConfigured("OpenAI compatible 還沒填模型") }
        let voice = config.voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !voice.isEmpty else { throw SpeechError.notConfigured("OpenAI compatible 還沒填語音") }
        var request = URLRequest(url: base.appending(path: "audio/speech"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // 本機服務（例如自架的相容伺服器）可以不用 key
        if let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "model": model,
            "input": text,
            "voice": voice,
            "response_format": format,
        ]
        let speed = min(max(config.speed, OpenAISpeechConfig.speedRange.lowerBound), OpenAISpeechConfig.speedRange.upperBound)
        // 1.0 是預設值，不送：不支援 speed 的服務才不會因為多一個欄位拒收
        if abs(speed - 1) > 0.001 { body["speed"] = speed }
        let instructions = config.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty { body["instructions"] = instructions }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// 服務說「不支援 mp3、請用 wav」：`response_format "mp3" is not supported … Supported: pcm, wav.`
    static func rejectsMP3(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("response_format") && m.contains("wav")
    }

    static let formatMemo = SpeechFormatMemo()
}

/// 記住哪些（base URL, 模型）要改要 wav。只在記憶體裡（app 重開後第一次朗讀會再試一次 mp3）。
final class SpeechFormatMemo: @unchecked Sendable {
    private let lock = NSLock()
    private var formats: [String: String] = [:]

    func format(for config: OpenAISpeechConfig) -> String {
        lock.lock(); defer { lock.unlock() }
        return formats[key(config)] ?? "mp3"
    }

    func remember(_ format: String, for config: OpenAISpeechConfig) {
        lock.lock(); defer { lock.unlock() }
        formats[key(config)] = format
    }

    private func key(_ c: OpenAISpeechConfig) -> String {
        c.baseURL.trimmingCharacters(in: .whitespacesAndNewlines) + "|" + c.model.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 一個語音模型與它支援的語音（OpenRouter 的 `/models` 會列 `supported_voices`；OpenAI 不列）。
public struct SpeechModelInfo: Equatable, Sendable, Identifiable {
    public let id: String
    public let voices: [String]

    public init(id: String, voices: [String]) {
        self.id = id
        self.voices = voices
    }
}

/// 設定頁「載入模型清單」：`GET {baseURL}/models?output_modalities=speech`。
public enum OpenAISpeechModelCatalog {
    public static func fetch(config: OpenAISpeechConfig, timeout: TimeInterval = 15,
                             session: URLSession = .shared) async throws -> [SpeechModelInfo] {
        guard let base = SpeechHTTP.validURL(config.baseURL) else {
            throw SpeechError.notConfigured("OpenAI compatible 的 base URL 不是合法的 http(s) 網址")
        }
        var components = URLComponents(url: base.appending(path: "models"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "output_modalities", value: "speech")]
        guard let url = components?.url else { throw SpeechError.notConfigured("base URL 組不出 /models") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (data, http) = try await SpeechHTTP.data(session, for: request)
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechError.http(status: http.statusCode, message: SpeechHTTP.errorMessage(from: data))
        }
        return try parse(data)
    }

    /// 有 `architecture.output_modalities` 的（OpenRouter）只留輸出語音的；都沒有的（OpenAI）只留名稱含 tts／speech 的；
    /// 這樣篩完是空的就全列（讓使用者自己挑）。
    static func parse(_ data: Data) throws -> [SpeechModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["data"] as? [[String: Any]] else {
            throw SpeechError.badAudio("模型清單的回應不是預期的格式")
        }
        var all: [(info: SpeechModelInfo, speech: Bool?)] = []
        for item in items {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            let voices = (item["supported_voices"] as? [Any])?.compactMap { $0 as? String } ?? []
            let outputs = ((item["architecture"] as? [String: Any])?["output_modalities"] as? [Any])?.compactMap { $0 as? String }
            let lower = id.lowercased()
            let speech = outputs.map { $0.contains("speech") || $0.contains("audio") }
                ?? (lower.contains("tts") || lower.contains("speech"))
            all.append((SpeechModelInfo(id: id, voices: voices), speech))
        }
        let picked = all.filter { $0.speech == true }.map(\.info)
        return (picked.isEmpty ? all.map(\.info) : picked).sorted { $0.id < $1.id }
    }
}
