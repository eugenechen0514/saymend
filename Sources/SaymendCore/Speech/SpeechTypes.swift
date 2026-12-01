import Foundation

/// 朗讀（文字轉語音）用哪個 provider。設定頁「朗讀」分頁選的就是它。
public enum TTSProviderKind: String, CaseIterable, Codable, Sendable {
    /// macOS 的 `/usr/bin/say`（預設，與原本的行為相同）
    case system
    /// MiniMax T2A v2 HTTP API
    case minimax
    /// OpenAI 相容的 `POST {baseURL}/audio/speech`（OpenAI、OpenRouter…）
    case openAICompat

    public var displayName: String {
        switch self {
        case .system: return "系統語音（macOS say）"
        case .minimax: return "MiniMax"
        case .openAICompat: return "OpenAI compatible"
        }
    }

    /// 錯誤訊息與 HUD 提示裡用的短名
    public var shortName: String {
        switch self {
        case .system: return "系統語音"
        case .minimax: return "MiniMax"
        case .openAICompat: return "OpenAI compatible"
        }
    }

    public var isCloud: Bool { self != .system }
}

public struct MiniMaxSpeechConfig: Equatable, Sendable {
    public static let defaultHost = "https://api.minimax.io"
    public static let defaultModel = "speech-2.8-turbo"
    public static let defaultVoiceID = "Chinese (Mandarin)_Reliable_Executive"
    /// 設定頁 Picker 列的型號（仍可自填其他型號）
    public static let knownModels = [
        "speech-2.8-turbo", "speech-2.8-hd", "speech-2.6-turbo", "speech-2.6-hd",
        "speech-02-turbo", "speech-02-hd",
    ]
    public static let speedRange: ClosedRange<Double> = 0.5...2

    public var host: String
    public var apiKey: String?
    public var model: String
    public var voiceID: String
    public var speed: Double

    public init(host: String = MiniMaxSpeechConfig.defaultHost, apiKey: String?,
                model: String = MiniMaxSpeechConfig.defaultModel,
                voiceID: String = MiniMaxSpeechConfig.defaultVoiceID, speed: Double = 1) {
        self.host = host
        self.apiKey = apiKey
        self.model = model
        self.voiceID = voiceID
        self.speed = speed
    }
}

public struct OpenAISpeechConfig: Equatable, Sendable {
    public static let defaultBaseURL = "https://api.openai.com/v1"
    public static let defaultModel = "gpt-4o-mini-tts"
    public static let defaultVoice = "alloy"
    public static let speedRange: ClosedRange<Double> = 0.25...4

    public var baseURL: String
    public var apiKey: String?
    public var model: String
    public var voice: String
    public var speed: Double
    /// 語氣說明（`instructions`）；空字串＝不送
    public var instructions: String

    public init(baseURL: String = OpenAISpeechConfig.defaultBaseURL, apiKey: String?,
                model: String = OpenAISpeechConfig.defaultModel, voice: String = OpenAISpeechConfig.defaultVoice,
                speed: Double = 1, instructions: String = "") {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.voice = voice
        self.speed = speed
        self.instructions = instructions
    }
}

/// 一次朗讀要用的全部設定（每次朗讀時從 `AppSettings` 現取，設定頁改了立即生效）。
public struct SpeechConfiguration: Equatable, Sendable {
    public var kind: TTSProviderKind
    /// 系統語音的名稱（`say -v` 的值）；nil＝系統預設
    public var systemVoice: String?
    public var miniMax: MiniMaxSpeechConfig
    public var openAI: OpenAISpeechConfig
    /// 雲端每一段合成的逾時（秒）
    public var requestTimeout: TimeInterval

    public init(kind: TTSProviderKind = .system, systemVoice: String? = nil,
                miniMax: MiniMaxSpeechConfig = MiniMaxSpeechConfig(apiKey: nil),
                openAI: OpenAISpeechConfig = OpenAISpeechConfig(apiKey: nil),
                requestTimeout: TimeInterval = 30) {
        self.kind = kind
        self.systemVoice = systemVoice
        self.miniMax = miniMax
        self.openAI = openAI
        self.requestTimeout = requestTimeout
    }
}

/// 一次朗讀的結果。
public struct SpeakOutcome: Equatable, Sendable {
    /// 設定選的 provider（退回系統語音時仍是原本選的那個）
    public let provider: TTSProviderKind
    /// 雲端失敗、改用系統語音唸完時的原因（給人看）；nil＝沒有退回
    public let fallbackReason: String?

    public init(provider: TTSProviderKind, fallbackReason: String? = nil) {
        self.provider = provider
        self.fallbackReason = fallbackReason
    }
}

/// 朗讀的請求。
public struct SpeakRequest: Equatable, Sendable {
    public var text: String
    /// 呼叫端指定的系統語音（`say -v`、mod 的 `/saymend voice`）。只用在系統語音與退回時；雲端 provider 忽略它
    public var requestedVoice: String?
    /// 雲端失敗時改用系統語音唸完。設定頁的「試聽」關掉它，才看得出設定哪裡錯
    public var allowFallback: Bool
    /// 指定 provider（試聽用）；nil＝照設定
    public var providerOverride: TTSProviderKind?

    public init(text: String, requestedVoice: String? = nil, allowFallback: Bool = true,
                providerOverride: TTSProviderKind? = nil) {
        self.text = text
        self.requestedVoice = requestedVoice
        self.allowFallback = allowFallback
        self.providerOverride = providerOverride
    }
}

/// 朗讀的入口（`SpeechService` 是正式實作；控制介面與遠端橋接只依賴這個介面）。
/// 取消＝取消呼叫它的 Task：播放停止、HTTP 取消、`say` 被結束，並拋出 `CancellationError`。
public protocol SpeechSpeaking: AnyObject, Sendable {
    func speak(_ request: SpeakRequest) async throws -> SpeakOutcome
}

/// 合成一段文字，回傳 mp3。
public protocol SpeechSynthesizing: Sendable {
    func synthesize(_ text: String) async throws -> Data
}

/// 播放一段音訊（mp3），播完才回傳。取消時停止播放並拋出 `CancellationError`。
public protocol AudioPlaying: Sendable {
    func play(_ audio: Data) async throws
}

/// 執行系統語音。取消時結束行程並拋出 `CancellationError`。
public protocol SystemSpeaking: Sendable {
    func say(_ text: String, voice: String?) async throws
}

/// 朗讀的錯誤。`errorDescription` 是給人看的中文，會出現在設定頁、HUD 提示與 CLI 的 stderr。
public enum SpeechError: Error, Equatable, LocalizedError {
    /// 設定不完整（沒填 API key、URL 不合法…）
    case notConfigured(String)
    /// HTTP 非 2xx
    case http(status: Int, message: String?)
    /// 服務回報的錯誤碼（MiniMax 的 `base_resp.status_code`）
    case api(code: Int, message: String)
    case timedOut
    case network(String)
    /// 回應裡沒有音訊，或音訊解不開
    case badAudio(String)
    /// `say` 失敗：結束碼與它在 stderr 說的話
    case sayFailed(status: Int32, message: String)
    /// 雲端失敗、退回的系統語音也失敗
    case fallbackFailed(primary: String, fallback: String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let why): return why
        case .http(let status, let message):
            if let message, !message.isEmpty { return "HTTP \(status)：\(message)" }
            return "HTTP \(status)"
        case .api(let code, let message): return "\(message)（\(code)）"
        case .timedOut: return "逾時"
        case .network(let why): return "連線失敗：\(why)"
        case .badAudio(let why): return "音訊無法播放：\(why)"
        case .sayFailed(let status, let message):
            return message.isEmpty ? "say 失敗（exit \(status)）" : "say 失敗：\(message)"
        case .fallbackFailed(let primary, let fallback):
            return "\(primary)；改用系統語音也失敗：\(fallback)"
        }
    }
}

/// 把 `URLSession` 的錯誤翻成 `SpeechError`（取消原樣拋出，不當成失敗）。
enum SpeechHTTP {
    static func data(_ session: URLSession, for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError {
            if e.code == .cancelled || Task.isCancelled { throw CancellationError() }
            if e.code == .timedOut { throw SpeechError.timedOut }
            throw SpeechError.network(e.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw SpeechError.network("不是 HTTP 回應") }
        return (data, http)
    }

    /// `{"error":{"message":"…"}}` 或 `{"error":"…"}` 或 `{"message":"…"}`；都不是就取前 200 字的純文字。
    static func errorMessage(from data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let error = object["error"] as? String { return error }
            if let message = object["message"] as? String { return message }
        }
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return String(text.prefix(200))
    }

    /// base URL 的合法性：必須是 http(s) 而且有 host。
    static func validURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}
