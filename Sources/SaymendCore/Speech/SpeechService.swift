import Foundation
import OSLog
import SaymendControl

/// 朗讀的正式實作：依設定選 provider；雲端 provider 切段合成、播一段時預取下一段；
/// 雲端失敗時（允許的話）從失敗的那一段起改用系統語音唸完。
///
/// 控制介面的 `saymend say`、遠端橋接的 `say`、設定頁的「試聽」都走這裡。
/// 紀錄（category `tts`）只有 provider、字數、段數、耗時與失敗原因，**不含朗讀內容**。
public final class SpeechService: SpeechSpeaking, @unchecked Sendable {
    public typealias SynthesizerFactory = @Sendable (TTSProviderKind, SpeechConfiguration) -> (any SpeechSynthesizing)?

    private let configuration: @Sendable () -> SpeechConfiguration
    private let makeSynthesizer: SynthesizerFactory
    private let player: any AudioPlaying
    private let system: any SystemSpeaking
    private let onFallback: @Sendable (String) -> Void
    private let firstLimit: Int
    private let limit: Int
    private static let log = Logger(subsystem: "io.saymend.app", category: "tts")

    /// - Parameters:
    ///   - configuration: 每次朗讀時現取（設定頁改了立即生效）
    ///   - onFallback: 退回系統語音時呼叫（app 用它顯示 HUD 提示）。參數是給人看的原因
    public init(configuration: @escaping @Sendable () -> SpeechConfiguration,
                makeSynthesizer: @escaping SynthesizerFactory = SpeechService.defaultSynthesizers(),
                player: any AudioPlaying = AudioDataPlayer(),
                system: any SystemSpeaking = SystemSayRunner(),
                onFallback: @escaping @Sendable (String) -> Void = { _ in },
                firstLimit: Int = SpeechTextSplitter.defaultFirstLimit,
                limit: Int = SpeechTextSplitter.defaultLimit) {
        self.configuration = configuration
        self.makeSynthesizer = makeSynthesizer
        self.player = player
        self.system = system
        self.onFallback = onFallback
        self.firstLimit = firstLimit
        self.limit = limit
    }

    public static func defaultSynthesizers(session: URLSession = .shared) -> SynthesizerFactory {
        { kind, config in
            switch kind {
            case .system:
                return nil
            case .minimax:
                return MiniMaxSpeechProvider(config: config.miniMax, timeout: config.requestTimeout, session: session)
            case .openAICompat:
                return OpenAICompatSpeechProvider(config: config.openAI, timeout: config.requestTimeout, session: session)
            }
        }
    }

    public func speak(_ request: SpeakRequest) async throws -> SpeakOutcome {
        let config = configuration()
        let kind = request.providerOverride ?? config.kind
        let text = String(request.text.prefix(ControlSpeech.maxCharacters))
        guard !SpeechTextSplitter.isBlank(text) else { return SpeakOutcome(provider: kind) }
        // 呼叫端指定的語音（mod 的 `/saymend voice`）是 macOS 的語音名稱：只用在系統語音與退回
        let systemVoice = request.requestedVoice ?? config.systemVoice
        let started = Date()

        guard kind.isCloud, let synthesizer = makeSynthesizer(kind, config) else {
            try await system.say(text, voice: systemVoice)
            Self.log.info("朗讀完成：系統語音，\(text.count) 字，\(Self.elapsed(since: started), privacy: .public)")
            return SpeakOutcome(provider: kind)
        }

        let segments = SpeechTextSplitter.split(text, firstLimit: firstLimit, limit: limit)
        do {
            try await playSegments(segments, with: synthesizer)
            Self.log.info("朗讀完成：\(kind.rawValue, privacy: .public)，\(text.count) 字，\(segments.count) 段，\(Self.elapsed(since: started), privacy: .public)")
            return SpeakOutcome(provider: kind)
        } catch let failure as SegmentFailure {
            let reason = Self.describe(failure.error, provider: kind)
            Self.log.error("朗讀失敗：\(kind.rawValue, privacy: .public) 第 \(failure.index + 1)/\(segments.count) 段：\(reason, privacy: .public)")
            guard request.allowFallback else { throw failure.error }
            onFallback(reason)
            let rest = segments[failure.index...].joined()
            do {
                try await system.say(rest, voice: systemVoice)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw SpeechError.fallbackFailed(primary: reason, fallback: error.localizedDescription)
            }
            Self.log.info("已改用系統語音唸完剩下的 \(rest.count) 字")
            return SpeakOutcome(provider: kind, fallbackReason: reason)
        }
    }

    /// 第幾段失敗、為什麼（取消不算失敗，原樣拋出 `CancellationError`）
    private struct SegmentFailure: Error {
        let index: Int
        let error: Error
    }

    private func playSegments(_ segments: [String], with synthesizer: any SpeechSynthesizing) async throws {
        var pending: Task<Data, Error>? = Task { try await synthesizer.synthesize(segments[0]) }
        // 被取消或失敗時，預取中的下一段也一併取消（不再花錢、不再出聲）
        defer { pending?.cancel() }
        for index in segments.indices {
            guard let current = pending else { break }
            let audio: Data
            do {
                audio = try await withTaskCancellationHandler {
                    try await current.value
                } onCancel: {
                    current.cancel()
                }
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                throw SegmentFailure(index: index, error: error)
            }
            let next = index + 1
            pending = next < segments.count ? Task { try await synthesizer.synthesize(segments[next]) } : nil
            do {
                try await player.play(audio)
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                throw SegmentFailure(index: index, error: error)
            }
        }
    }

    /// 「MiniMax：…」這種給人看的原因；provider 自己的訊息已帶名稱時不重複。
    static func describe(_ error: Error, provider: TTSProviderKind) -> String {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return message.hasPrefix(provider.shortName) ? message : "\(provider.shortName)：\(message)"
    }

    private static func elapsed(since start: Date) -> String {
        String(format: "%.1fs", Date().timeIntervalSince(start))
    }
}

/// 退回提示的節流：同一個原因 `interval` 秒內只提示一次（loop 模式每則回覆都會朗讀，不能每次都跳）。
public final class FallbackNoticeGate: @unchecked Sendable {
    private let interval: TimeInterval
    private let now: () -> Date
    private let lock = NSLock()
    private var last: (reason: String, at: Date)?

    public init(interval: TimeInterval = 60, now: @escaping () -> Date = Date.init) {
        self.interval = interval
        self.now = now
    }

    public func shouldNotify(_ reason: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let t = now()
        if let last, last.reason == reason, t.timeIntervalSince(last.at) < interval { return false }
        last = (reason, t)
        return true
    }
}
