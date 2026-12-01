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
        let request = try makeRequest(text)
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

    func makeRequest(_ text: String) throws -> URLRequest {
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
            "response_format": "mp3",
        ]
        let speed = min(max(config.speed, OpenAISpeechConfig.speedRange.lowerBound), OpenAISpeechConfig.speedRange.upperBound)
        // 1.0 是預設值，不送：不支援 speed 的服務才不會因為多一個欄位拒收
        if abs(speed - 1) > 0.001 { body["speed"] = speed }
        let instructions = config.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.isEmpty { body["instructions"] = instructions }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
