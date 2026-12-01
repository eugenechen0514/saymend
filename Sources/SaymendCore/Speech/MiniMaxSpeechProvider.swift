import Foundation

/// MiniMax T2A v2（同步 HTTP）：`POST {host}/v1/t2a_v2`，回應的 `data.audio` 是 hex 編碼的 mp3。
/// API 文件：https://platform.minimax.io/docs/api-reference/speech-t2a-http
public struct MiniMaxSpeechProvider: SpeechSynthesizing {
    public let config: MiniMaxSpeechConfig
    public let timeout: TimeInterval
    private let session: URLSession

    public init(config: MiniMaxSpeechConfig, timeout: TimeInterval, session: URLSession = .shared) {
        self.config = config
        self.timeout = timeout
        self.session = session
    }

    public func synthesize(_ text: String) async throws -> Data {
        let request = try makeRequest(text)
        let (data, http) = try await SpeechHTTP.data(session, for: request)
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechError.http(status: http.statusCode, message: Self.baseRespMessage(data) ?? SpeechHTTP.errorMessage(from: data))
        }
        return try Self.decodeAudio(data)
    }

    func makeRequest(_ text: String) throws -> URLRequest {
        let url = try Self.endpoint(host: config.host, path: "v1/t2a_v2")
        guard let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.notConfigured("MiniMax 還沒填 API key")
        }
        let voice = config.voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !voice.isEmpty else { throw SpeechError.notConfigured("MiniMax 還沒填語音（voice_id）") }
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw SpeechError.notConfigured("MiniMax 還沒填模型") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": model,
            "text": text,
            "stream": false,
            "output_format": "hex",
            "language_boost": "auto",
            "voice_setting": [
                "voice_id": voice,
                "speed": min(max(config.speed, MiniMaxSpeechConfig.speedRange.lowerBound), MiniMaxSpeechConfig.speedRange.upperBound),
                "vol": 1,
                "pitch": 0,
            ] as [String: Any],
            "audio_setting": [
                "sample_rate": 32000,
                "bitrate": 128000,
                "format": "mp3",
                "channel": 1,
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `{host}/{path}`：host 可以帶或不帶結尾的 `/`。
    static func endpoint(host: String, path: String) throws -> URL {
        guard let base = SpeechHTTP.validURL(host) else {
            throw SpeechError.notConfigured("MiniMax 的 host 不是合法的 http(s) 網址")
        }
        return base.appending(path: path)
    }

    /// 解出 mp3。`base_resp.status_code` 不是 0 就是失敗（即使 HTTP 200）。
    static func decodeAudio(_ data: Data) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpeechError.badAudio("回應不是 JSON")
        }
        if let failure = apiFailure(object) { throw failure }
        guard let payload = object["data"] as? [String: Any], let hex = payload["audio"] as? String, !hex.isEmpty else {
            throw SpeechError.badAudio("回應裡沒有音訊")
        }
        guard let audio = Data(hexString: hex) else { throw SpeechError.badAudio("音訊不是合法的 hex") }
        return audio
    }

    static func apiFailure(_ object: [String: Any]) -> SpeechError? {
        guard let base = object["base_resp"] as? [String: Any],
              let code = (base["status_code"] as? NSNumber)?.intValue, code != 0 else { return nil }
        let raw = (base["status_msg"] as? String) ?? ""
        return .api(code: code, message: explain(code: code, raw: raw))
    }

    private static func baseRespMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              case .api(_, let message)? = apiFailure(object) else { return nil }
        return message
    }

    /// 常見錯誤碼的中文說明（https://platform.minimax.io/docs/api-reference/errorcode），後面附原文。
    static func explain(code: Int, raw: String) -> String {
        let meaning: String? = {
            switch code {
            case 1002, 1039: return "請求太頻繁"
            case 1004, 2049: return "API key 無效"
            case 1008, 2053: return "餘額不足"
            case 1026, 1027: return "內容被判定為敏感"
            case 1042: return "文字裡不可見字元太多"
            case 1045: return "同時進行的請求太多"
            case 2013: return "參數不合法"
            case 2022: return "模型不存在"
            case 2069: return "模型已停用"
            case 2042: return "沒有這個語音的使用權"
            case 2043: return "這個模型不支援這個語音"
            case 2054: return "語音（voice_id）不存在"
            case 2064: return "服務忙碌"
            default: return nil
            }
        }()
        switch (meaning, raw.isEmpty) {
        case (let m?, true): return "MiniMax：\(m)"
        case (let m?, false): return "MiniMax：\(m)：\(raw)"
        case (nil, false): return "MiniMax：\(raw)"
        case (nil, true): return "MiniMax 回報錯誤"
        }
    }
}

/// MiniMax 帳號可用的語音（設定頁的「載入語音清單」）。
public struct MiniMaxVoice: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// system／voice_cloning／voice_generation
    public let category: String

    public init(id: String, name: String, category: String) {
        self.id = id
        self.name = name
        self.category = category
    }

    /// Picker 顯示：名稱與 id 不同時兩個都列
    public var label: String { name.isEmpty || name == id ? id : "\(name)（\(id)）" }
}

public enum MiniMaxVoiceCatalog {
    /// `POST {host}/v1/get_voice`，`{"voice_type":"all"}`。
    public static func fetch(config: MiniMaxSpeechConfig, timeout: TimeInterval = 15,
                             session: URLSession = .shared) async throws -> [MiniMaxVoice] {
        let url = try MiniMaxSpeechProvider.endpoint(host: config.host, path: "v1/get_voice")
        guard let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw SpeechError.notConfigured("MiniMax 還沒填 API key")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["voice_type": "all"])
        let (data, http) = try await SpeechHTTP.data(session, for: request)
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechError.http(status: http.statusCode, message: SpeechHTTP.errorMessage(from: data))
        }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [MiniMaxVoice] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpeechError.badAudio("語音清單的回應不是 JSON")
        }
        if let failure = MiniMaxSpeechProvider.apiFailure(object) { throw failure }
        var voices: [MiniMaxVoice] = []
        for (field, category) in [("system_voice", "system"), ("voice_cloning", "voice_cloning"),
                                  ("voice_generation", "voice_generation")] {
            for item in object[field] as? [[String: Any]] ?? [] {
                guard let id = item["voice_id"] as? String, !id.isEmpty else { continue }
                voices.append(MiniMaxVoice(id: id, name: (item["voice_name"] as? String) ?? "", category: category))
            }
        }
        return voices
    }
}

extension Data {
    /// 兩個字元一個位元組；長度是奇數或有非 hex 字元就回 nil。
    init?(hexString: String) {
        let utf8 = Array(hexString.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
            default: return nil
            }
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let hi = nibble(utf8[i]), let lo = nibble(utf8[i + 1]) else { return nil }
            bytes.append(hi << 4 | lo)
            i += 2
        }
        self.init(bytes)
    }
}
