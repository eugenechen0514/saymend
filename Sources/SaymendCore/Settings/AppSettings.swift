import Foundation

/// OCR 螢幕語境模式（規格 §4.7）。預設 `.off`（opt-in）：螢幕擷取最具侵入性。
public enum OCRContextMode: String, CaseIterable, Codable, Sendable {
    /// 不截圖
    case off
    /// 僅備援：輔助使用（AX）讀不到游標前後文時才截圖（原「啟用 OCR 備援」開關的行為）
    case fallback
    /// 一律附加：AX 讀得到前後文也照樣截圖，補上欄位以外的可見文字（如聊天視窗的上方訊息）
    case always

    /// 設定頁顯示字串（文案歸屬 Core，比照 ModifierKey.displayName）
    public var displayName: String {
        switch self {
        case .off: return "關閉"
        case .fallback: return "僅備援"
        case .always: return "一律附加"
        }
    }

    /// 這次聽寫要不要截圖。安全欄位一律不截（與模式無關）；`.fallback` 只在
    /// 前後文兩邊都讀不到時動用（規格 §4.7 降級序）。
    public func shouldCapture(contextBefore: String?, contextAfter: String?, isSecure: Bool) -> Bool {
        guard !isSecure else { return false }
        switch self {
        case .off: return false
        case .fallback: return contextBefore == nil && contextAfter == nil
        case .always: return true
        }
    }
}

/// App 設定（規格 §4.9）。一般值進 UserDefaults；API key 進 SecretStore。
///
/// `@unchecked Sendable`（三件事誠實揭露，勿以「stored 全 let」誤讀）：
/// ① `defaults`（UserDefaults）與 `secrets`（SecretStore）皆為 `let`、底層 thread-safe。
/// ② `sessionLanguageOverride`／`sessionCoreModeID` 是兩個純記憶體 stored `var`，MainActor-by-convention
///    （非編譯器強制）；本標記**不**為其提供跨執行緒安全，僅約定由 MainActor 存取，標記前後風險不變。
/// ③ 本標記只是把既有 de facto 契約顯式化：M1 起 `OpenAICompatProvider.complete()` 已在背景 executor
///    呼叫 `configProvider()`（即 defaults/secrets-backed 存取早已跨執行緒），非新開風險。
public final class AppSettings: @unchecked Sendable {
    public static let apiKeyKey = "openaiCompatAPIKey"
    public static let whisperAPIKeyKey = "whisperAPIKey"   // 與 LLM key 分離：可能是不同服務
    /// 朗讀的 API key：與 LLM、Whisper 的分開存（可能是不同服務）
    public static let ttsMiniMaxAPIKeyKey = "ttsMiniMaxAPIKey"
    public static let ttsOpenAIAPIKeyKey = "ttsOpenAICompatAPIKey"

    private enum K {
        /// 舊版的單一熱鍵（`rightCommand`／`rightOption`／`rightControl`）：只在升級時讀
        static let legacyHotkey = "hotkey"
        static let holdHotkey = "holdHotkey"
        static let toggleHotkey = "toggleHotkey"
        static let outputLanguage = "outputLanguage"
        static let llmBaseURL = "llmBaseURL"
        static let llmModel = "llmModel"
        static let asrLocale = "asrLocaleIdentifier"
        static let customSystemPrompt = "customSystemPrompt"
        static let styleRulesOverride = "styleRulesOverride"
        static let historyEnabled = "historyEnabled"
        static let remoteHosts = "remoteHosts"
        // 聽寫用的輸入裝置（輸入裝置 spec §5.2）。key 名一旦改動，使用者的選擇就等同被清空，
        // `AudioInputDeviceTests` 以字面值釘住。
        static let audioInputDeviceUID = "audioInputDeviceUID"
        static let audioInputDeviceName = "audioInputDeviceName"
        // 朗讀（設定 › 朗讀）
        static let ttsProviderKind = "ttsProviderKind"
        static let ttsSystemVoice = "ttsSystemVoice"
        static let ttsMiniMaxHost = "ttsMiniMaxHost"
        static let ttsMiniMaxModel = "ttsMiniMaxModel"
        static let ttsMiniMaxVoiceID = "ttsMiniMaxVoiceID"
        static let ttsMiniMaxSpeed = "ttsMiniMaxSpeed"
        static let ttsOpenAIBaseURL = "ttsOpenAIBaseURL"
        static let ttsOpenAIModel = "ttsOpenAIModel"
        static let ttsOpenAIVoice = "ttsOpenAIVoice"
        static let ttsOpenAISpeed = "ttsOpenAISpeed"
        static let ttsOpenAIInstructions = "ttsOpenAIInstructions"
        static let ttsRequestTimeout = "ttsRequestTimeout"
        static let historyRetentionDays = "historyRetentionDays"
        static let ocrContextMode = "ocrContextMode"
        // 舊版布林開關的 key：只讀不寫，用來把既有使用者的選擇遷移成 `ocrContextMode`。
        static let legacyOCRContextEnabled = "ocrContextEnabled"
        // Esc 退字的兩個邊界（issue #46）。key 字面值是 persistence 契約，測試以字面值釘住。
        static let escapeRetractsPolishedText = "escapeRetractsPolishedText"
        static let escapeRetractsFrozenSession = "escapeRetractsFrozenSession"
        // raw 上屏焦點閘門的保險絲（issue #37）。key 字面值同樣是 persistence 契約，測試以字面值釘住。
        static let rawAppendGateEnabled = "rawAppendGateEnabled"
        static let defaultCoreModeID = "defaultCoreModeID"
        static let providerKind = "providerKind"
        static let cliPathOverride = "claudeCLIPathOverride"
        static let cliModel = "claudeCLIModel"
        static let oaiPolishTimeout = "oaiPolishTimeout"
        static let oaiEditTimeout = "oaiEditTimeout"
        static let cliPolishTimeout = "cliPolishTimeout"
        static let cliEditTimeout = "cliEditTimeout"
        static let asrEngineKind = "asrEngineKind"
        static let whisperBaseURL = "whisperBaseURLString"
        static let whisperModel = "whisperModel"
        static let whisperTimeout = "whisperTimeout"
        static let whisperLocalModelPath = "whisperLocalModelPath"
        static let whisperLocalScanRoots = "whisperLocalScanRoots"
        static let whisperModelWaitTimeout = "whisperModelWaitTimeout"
        // 串流參數（issue #15）。key 名一旦改動，既有使用者調好的值就等同被清空，
        // `WhisperStreamingSettingsTests` 以字面值釘住這幾個名字。
        static let streamRequiredSegments = "whisperStreamRequiredSegments"
        static let streamSilenceThreshold = "whisperStreamSilenceThreshold"
        static let streamUseVAD = "whisperStreamUseVAD"
        static let streamEnergyWindow = "whisperStreamEnergyWindow"
        static let streamCompressionCheckWindow = "whisperStreamCompressionCheckWindow"
        static let streamLogProbThreshold = "whisperStreamLogProbThreshold"
        static let streamCompressionRatioThreshold = "whisperStreamCompressionRatioThreshold"

        /// 「還原預設」移除的 key 集合。少列一個就會出現「按了還原但那一項沒回去」的鬼打牆。
        static let allStreamKeys = [
            streamRequiredSegments, streamSilenceThreshold, streamUseVAD, streamEnergyWindow,
            streamCompressionCheckWindow, streamLogProbThreshold, streamCompressionRatioThreshold,
        ]
    }

    private let defaults: UserDefaults
    private let secrets: any SecretStore

    public init(defaults: UserDefaults = .standard, secrets: any SecretStore = KeychainStore()) {
        self.defaults = defaults
        self.secrets = secrets
    }

    /// 按住模式的熱鍵（按下錄、放開停）。沒設過時沿用舊版單一熱鍵（當時按住＝錄音），新安裝預設按住右 Command。
    public var holdHotkey: HotkeyBinding {
        get {
            if let stored = defaults.string(forKey: K.holdHotkey).flatMap(HotkeyBinding.init(storageValue:)) {
                return stored
            }
            return HotkeyBinding(trigger: .single, key: legacyHotkey ?? .rightCommand)
        }
        set { defaults.set(newValue.storageValue, forKey: K.holdHotkey) }
    }

    /// 點按模式的熱鍵（第一次開、第二次關）。預設關閉；按鍵預設右 Option，舊版熱鍵就是右 Option 時改用右 Command，
    /// 使用者打開時不會一開始就和按住熱鍵衝突。
    public var toggleHotkey: HotkeyBinding {
        get {
            if let stored = defaults.string(forKey: K.toggleHotkey).flatMap(HotkeyBinding.init(storageValue:)) {
                return stored
            }
            return HotkeyBinding(trigger: .off, key: holdHotkey.key == .rightOption ? .rightCommand : .rightOption)
        }
        set { defaults.set(newValue.storageValue, forKey: K.toggleHotkey) }
    }

    /// 舊版設定只有三個值，raw value 與 `ModifierKey` 同名
    private var legacyHotkey: ModifierKey? {
        guard let raw = defaults.string(forKey: K.legacyHotkey),
              ["rightCommand", "rightOption", "rightControl"].contains(raw) else { return nil }
        return ModifierKey(rawValue: raw)
    }

    public var outputLanguage: OutputLanguage {
        get { defaults.string(forKey: K.outputLanguage).flatMap(OutputLanguage.init(rawValue:)) ?? .followSpeech }
        set { defaults.set(newValue.rawValue, forKey: K.outputLanguage) }
    }

    public var llmBaseURLString: String {
        get { defaults.string(forKey: K.llmBaseURL) ?? "https://api.openai.com/v1" }
        set { defaults.set(newValue, forKey: K.llmBaseURL) }
    }

    public var llmModel: String {
        get { defaults.string(forKey: K.llmModel) ?? "gpt-4o-mini" }
        set { defaults.set(newValue, forKey: K.llmModel) }
    }

    public var asrLocaleIdentifier: String {
        get { defaults.string(forKey: K.asrLocale) ?? "zh-TW" }
        set { defaults.set(newValue, forKey: K.asrLocale) }
    }

    // MARK: - ASR 引擎（M8 spec §3.4）

    public var asrEngineKind: ASREngineKind {
        get { defaults.string(forKey: K.asrEngineKind).flatMap(ASREngineKind.init(rawValue:)) ?? .speechAnalyzer }
        set { defaults.set(newValue.rawValue, forKey: K.asrEngineKind) }
    }

    public var whisperBaseURLString: String {
        get { defaults.string(forKey: K.whisperBaseURL) ?? "" }
        set { defaults.set(newValue, forKey: K.whisperBaseURL) }
    }

    public var whisperModel: String {
        get { defaults.string(forKey: K.whisperModel) ?? "whisper-1" }
        set { defaults.set(newValue, forKey: K.whisperModel) }
    }

    public var whisperAPIKey: String? {
        get { try? secrets.get(forKey: Self.whisperAPIKeyKey) }
        set {
            if let v = newValue, !v.isEmpty {
                try? secrets.set(v, forKey: Self.whisperAPIKeyKey)
            } else {
                try? secrets.delete(forKey: Self.whisperAPIKeyKey)
            }
        }
    }

    /// 預設取 timeoutRange 上限：滿 10 分鐘錄音約 19MB，60s 內完成上傳＋辨識並不保險（spec §6.2）
    public var whisperTimeout: TimeInterval {
        get { readTimeout(K.whisperTimeout, default: 120) }
        set { defaults.set(newValue, forKey: K.whisperTimeout) }
    }

    /// base URL 未設定或非法時回 nil——呼叫端據此 fail-closed（spec §4.7）
    public func whisperConfig() -> WhisperRemoteConfig? {
        let raw = whisperBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return WhisperRemoteConfig(baseURL: url, apiKey: whisperAPIKey,
                                   model: whisperModel, timeout: whisperTimeout)
    }

    // MARK: - 本機 WhisperKit（M9 spec §5）

    public var whisperLocalModelPath: URL? {
        get { defaults.string(forKey: K.whisperLocalModelPath).map { URL(filePath: $0) } }
        set { defaults.set(newValue?.path, forKey: K.whisperLocalModelPath) }
    }

    public var whisperLocalScanRoots: [URL] {
        get { (defaults.array(forKey: K.whisperLocalScanRoots) as? [String] ?? []).map { URL(filePath: $0) } }
        set { defaults.set(newValue.map(\.path), forKey: K.whisperLocalScanRoots) }
    }

    /// 永回非 optional：selectedModelPath 為 nil 時交引擎映射「未選擇本機模型」（契約單一）
    public func whisperLocalConfig() -> WhisperLocalConfig {
        WhisperLocalConfig(selectedModelPath: whisperLocalModelPath,
                           extraScanRoots: whisperLocalScanRoots,
                           modelWaitTimeout: whisperModelWaitTimeout)
    }

    /// 聽寫時等模型載入的上限（秒，issue #17）。
    ///
    /// **逾時只放棄這次聽寫，不中止載入**——ANE 載入是同步 XPC 等待，停不掉
    /// （見 `awaitBounded`）。載入會繼續在背景跑完，下一次聽寫就能用。
    ///
    /// 預設 15 秒的依據不是量測而是使用情境：使用者正按著熱鍵站在那裡，冷載入
    /// （實測 543～1297 秒）不可能在他還記得要講什麼的時間內完成。
    ///
    /// **不要拿「暖快取只要 2.26 秒」來論證這個值。** 暖載入確實存在（2026-08-26 用 tiny
    /// 複驗到 2.47 秒），但 ANE 編譯快取在載入完成後**數分鐘內就被系統清除**
    /// （實測存活 1～6 分鐘，見 #23）——只有「關掉 App 後立刻再開」才是暖的。
    /// 正常使用情境下每一次啟動都是完整重編：large-v3_turbo 實測 632／694／671 秒。
    ///
    /// 這個上限站得住腳的理由只有一個：使用者正按著熱鍵站在那裡，而十分鐘的載入
    /// 無論如何等不到。
    /// 讀取防線比照 `readInt`：超界或型別不符**回落預設而非夾到邊界**——邊界是使用者
    /// 從未選過的值。
    public var whisperModelWaitTimeout: TimeInterval {
        get {
            guard let v = defaults.object(forKey: K.whisperModelWaitTimeout) as? Double,
                  v.isFinite, Self.modelWaitTimeoutRange.contains(v) else { return 15 }
            return v
        }
        set { defaults.set(newValue, forKey: K.whisperModelWaitTimeout) }
    }

    /// 下限 5 秒：留給「模型其實已經快好了」的情形一點餘裕，不至於一按就放棄。
    /// 上限 600 秒：超過十分鐘還按著熱鍵等，已經不是「等一下」而是該去做別的事了。
    public static let modelWaitTimeoutRange: ClosedRange<Double> = 5...600

    // MARK: - 本機串流參數（issue #15）
    //
    // 讀取防線比照 `readTimeout`：缺失／型別不符／非有限／超出合理範圍一律**回落套件預設**，
    // 不夾到邊界值——邊界是使用者從未選過的值，套件預設才是已知良好的那個。
    // 設定與模型無關，換模型不影響（`streamingOptionsSurviveModelChange`）。

    public var streamRequiredSegments: Int {
        get {
            readInt(K.streamRequiredSegments,
                    default: WhisperStreamingOptions.packageDefault.requiredSegmentsForConfirmation,
                    in: WhisperStreamingOptions.requiredSegmentsRange)
        }
        set { defaults.set(newValue, forKey: K.streamRequiredSegments) }
    }

    public var streamSilenceThreshold: Double {
        get {
            readDouble(K.streamSilenceThreshold,
                       default: Double(WhisperStreamingOptions.packageDefault.silenceThreshold),
                       in: WhisperStreamingOptions.silenceThresholdRange)
        }
        set { defaults.set(newValue, forKey: K.streamSilenceThreshold) }
    }

    public var streamUseVAD: Bool {
        get { defaults.object(forKey: K.streamUseVAD) as? Bool ?? WhisperStreamingOptions.packageDefault.useVAD }
        set { defaults.set(newValue, forKey: K.streamUseVAD) }
    }

    public var streamRelativeEnergyWindow: Int {
        get {
            readInt(K.streamEnergyWindow,
                    default: WhisperStreamingOptions.packageDefault.relativeEnergyWindow,
                    in: WhisperStreamingOptions.relativeEnergyWindowRange)
        }
        set { defaults.set(newValue, forKey: K.streamEnergyWindow) }
    }

    public var streamCompressionCheckWindow: Int {
        get {
            readInt(K.streamCompressionCheckWindow,
                    default: WhisperStreamingOptions.packageDefault.compressionCheckWindow,
                    in: WhisperStreamingOptions.compressionCheckWindowRange)
        }
        set { defaults.set(newValue, forKey: K.streamCompressionCheckWindow) }
    }

    public var streamLogProbThreshold: Double {
        get {
            readDouble(K.streamLogProbThreshold,
                       default: Double(WhisperStreamingOptions.packageLogProbThreshold),
                       in: WhisperStreamingOptions.logProbThresholdRange)
        }
        set { defaults.set(newValue, forKey: K.streamLogProbThreshold) }
    }

    public var streamCompressionRatioThreshold: Double {
        get {
            readDouble(K.streamCompressionRatioThreshold,
                       default: Double(WhisperStreamingOptions.packageCompressionRatioThreshold),
                       in: WhisperStreamingOptions.compressionRatioThresholdRange)
        }
        set { defaults.set(newValue, forKey: K.streamCompressionRatioThreshold) }
    }

    /// 串流辨識參數。**每次呼叫現讀**（不做啟動快照），故設定改完下一次聽寫就生效。
    public func whisperStreamingOptions() -> WhisperStreamingOptions {
        WhisperStreamingOptions(
            requiredSegmentsForConfirmation: streamRequiredSegments,
            silenceThreshold: Float(streamSilenceThreshold),
            useVAD: streamUseVAD,
            relativeEnergyWindow: streamRelativeEnergyWindow,
            compressionCheckWindow: streamCompressionCheckWindow,
            logProbThreshold: Float(streamLogProbThreshold),
            compressionRatioThreshold: Float(streamCompressionRatioThreshold))
    }

    /// 「還原預設」：移除 key 而非寫入一份預設值的複本，讓狀態回到與從未調過完全相同。
    public func resetStreamingOptions() {
        for key in K.allStreamKeys { defaults.removeObject(forKey: key) }
    }

    /// 整數版讀取防線。型別不符（舊版寫成字串、手改 plist）與超範圍都回預設。
    private func readInt(_ key: String, default def: Int, in range: ClosedRange<Int>) -> Int {
        guard let v = defaults.object(forKey: key) as? Int, range.contains(v) else { return def }
        return v
    }

    /// 浮點版讀取防線。
    ///
    /// **誠實說明**：`isFinite` 這一關在此是冗餘的——NaN 的所有比較都是 false，範圍檢查
    /// 本來就會擋下它；±Inf 也一樣超界。它擋得住的輸入，範圍檢查也擋得住，因此**測試無法
    /// 單獨驅動它**。保留是因為「不是數字」與「超出範圍」是兩種不同的損毀，各自寫明比
    /// 倚賴 NaN 比較語意的巧合來得清楚（`readTimeout` 亦同）。不得宣稱它有測試覆蓋。
    private func readDouble(_ key: String, default def: Double, in range: ClosedRange<Float>) -> Double {
        guard let v = defaults.object(forKey: key) as? Double, v.isFinite else { return def }
        guard v >= Double(range.lowerBound), v <= Double(range.upperBound) else { return def }
        return v
    }

    /// prompt 第 4 層：使用者全域自訂 system prompt（規格 §4.4；空字串＝未設定）
    public var customSystemPrompt: String {
        get { defaults.string(forKey: K.customSystemPrompt) ?? "" }
        set { defaults.set(newValue, forKey: K.customSystemPrompt) }
    }

    /// prompt 第 3 層覆寫：nil＝用內建預設（規格 §4.11「做成可編輯的輸出風格設定」）
    public var styleRulesOverride: String? {
        get {
            let v = defaults.string(forKey: K.styleRulesOverride)
            return (v?.isEmpty ?? true) ? nil : v
        }
        set { defaults.set(newValue ?? "", forKey: K.styleRulesOverride) }
    }

    /// 聽寫用的輸入裝置（輸入裝置 spec §5.2）。沒有值＝系統預設。
    /// **只有 App 的 `AudioDeviceCatalog` 會寫它**（選單列與設定頁都經由 catalog 改選擇）；收音元件開麥時讀它。
    public var audioInputSelection: AudioInputSelection {
        get {
            guard let uid = defaults.string(forKey: K.audioInputDeviceUID), !uid.isEmpty else { return .systemDefault }
            return .device(uid: uid, lastKnownName: defaults.string(forKey: K.audioInputDeviceName) ?? uid)
        }
        set {
            switch newValue {
            case .systemDefault:
                defaults.removeObject(forKey: K.audioInputDeviceUID)
                defaults.removeObject(forKey: K.audioInputDeviceName)
            case .device(let uid, let name):
                defaults.set(uid, forKey: K.audioInputDeviceUID)
                defaults.set(name, forKey: K.audioInputDeviceName)
            }
        }
    }

    /// 聽寫歷史開關（規格 §4.9；預設開，供回查除錯）
    public var historyEnabled: Bool {
        get { defaults.object(forKey: K.historyEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: K.historyEnabled) }
    }

    /// Esc 是否連已落定的潤飾結果一起退掉（issue #46）。預設開：取消的心智模型是「這次不算」；
    /// 若預設只退 raw，會留下使用者得再手動清掉的半截文字。關閉時只退 raw（含潤飾在途與正在說的），
    /// 保留已潤飾落定的部分。
    public var escapeRetractsPolishedText: Bool {
        get { readBool(K.escapeRetractsPolishedText, default: true) }
        set { defaults.set(newValue, forKey: K.escapeRetractsPolishedText) }
    }

    /// 凍結後按 Esc 是否仍退回本 session 的文字（issue #46）。預設關：凍結的契約是使用者動手後程式不再改欄位。
    /// 開啟後仍受 verified AX 規則約束（#44）：只替換 session 範圍、凍結後手打在範圍外的字保留；
    /// 手打進範圍內＝內容不符、無 AX＝無法驗證，兩者都一個字不動只提示。
    public var escapeRetractsFrozenSession: Bool {
        get { readBool(K.escapeRetractsFrozenSession, default: false) }
        set { defaults.set(newValue, forKey: K.escapeRetractsFrozenSession) }
    }

    /// raw 上屏的寫入前焦點閘門總開關（issue #37）。**這是保險絲，不是功能**：
    /// `CFEqual` 在真實 App 上把同一欄位判成兩個 element 的機率沒有實測數據，若誤判率偏高，
    /// 使用者會看到不該出現的跳過，而目前沒有任何辦法關掉。預設開——閘門本身是 #37 的修復。
    /// 關閉只讓 `.different` 退回「照常寫」（等同 `.unknown`）；**密碼欄位的保護不受影響**：
    /// `.secureField` 兩種形態（AX 明說的、與 AX 問不出 subrole 而 fail closed 的）照樣硬停整段聽寫。
    /// 規格 §5.3 是硬規則，保險絲不能把它一起燒掉（政策在 `InsertionCoordinator.focusGateBlock()`）。
    /// 刻意不做 UI（defaults-only）：這是給誤判時的緊急出口，不是要邀請使用者關掉安全機制。
    public var rawAppendGateEnabled: Bool {
        get { readBool(K.rawAppendGateEnabled, default: true) }
        set { defaults.set(newValue, forKey: K.rawAppendGateEnabled) }
    }

    /// UserDefaults 會把 `Int` bridge 成 `NSNumber`，直接 `as? Bool` 會把 1 誤收為 true。
    /// 先核對 Core Foundation type ID，才能真的做到「型別錯誤回落預設」。
    private func readBool(_ key: String, default defaultValue: Bool) -> Bool {
        guard let object = defaults.object(forKey: key),
              CFGetTypeID(object as CFTypeRef) == CFBooleanGetTypeID(),
              let value = object as? Bool else { return defaultValue }
        return value
    }

    /// OCR 螢幕語境模式（規格 §4.7）。預設 `.off`（opt-in）。不論模式為何，仍需非安全欄位
    /// 且螢幕錄製權限已授權才會實際截圖。
    ///
    /// 遷移：新 key 沒有值時沿用舊版布林開關——舊的 `true` 對應 `.fallback`（行為完全相同），
    /// `false`／未設定對應 `.off`。寫入只寫新 key；舊 key 保留不動，新 key 一旦存在就以新 key 為準。
    public var ocrContextMode: OCRContextMode {
        get {
            if let raw = defaults.string(forKey: K.ocrContextMode),
               let mode = OCRContextMode(rawValue: raw) {
                return mode
            }
            return (defaults.object(forKey: K.legacyOCRContextEnabled) as? Bool ?? false) ? .fallback : .off
        }
        set { defaults.set(newValue.rawValue, forKey: K.ocrContextMode) }
    }

    /// 歷史保留天數（規格 §4.9「可設保留天數」；啟動時清除過期）
    public var historyRetentionDays: Int {
        get {
            let v = defaults.integer(forKey: K.historyRetentionDays)
            return v > 0 ? v : 30
        }
        set { defaults.set(newValue, forKey: K.historyRetentionDays) }
    }

    /// per-session 臨時語系覆蓋（規格 §4.5 快速切換）。純記憶體：不持久化，
    /// session 封存時由 DictationController 清除。解析序：本值 > profile 固定語系 > outputLanguage。
    public var sessionLanguageOverride: OutputLanguage?

    /// 全域預設核心模式（規格 §3.2）。nil＝未設定，解析式落到內建預設。
    public var defaultCoreModeID: String? {
        get { defaults.string(forKey: K.defaultCoreModeID) }
        set {
            if let v = newValue { defaults.set(v, forKey: K.defaultCoreModeID) }
            else { defaults.removeObject(forKey: K.defaultCoreModeID) }
        }
    }

    /// per-session 臨時核心模式覆蓋（規格 §3.2）。純記憶體、不寫 UserDefaults。
    /// Session 封存時由 DictationController.archiveSession 清除。
    public var sessionCoreModeID: String?

    public var llmAPIKey: String? {
        get { try? secrets.get(forKey: Self.apiKeyKey) }
        set {
            if let v = newValue, !v.isEmpty {
                try? secrets.set(v, forKey: Self.apiKeyKey)
            } else {
                try? secrets.delete(forKey: Self.apiKeyKey)
            }
        }
    }

    public func openAIConfig() -> OpenAICompatConfig {
        let url = URL(string: llmBaseURLString) ?? URL(string: "https://api.openai.com/v1")!
        return OpenAICompatConfig(baseURL: url, apiKey: llmAPIKey, model: llmModel)
    }

    // MARK: - Provider 選擇與 per-provider timeout（spec §5/§6）

    /// 使用者設定值合法範圍（configured deadline；runner 收到的剩餘 budget 不在此限——spec §5）
    public static let timeoutRange: ClosedRange<TimeInterval> = 1...120

    public var providerKind: ProviderKind {
        get { defaults.string(forKey: K.providerKind).flatMap(ProviderKind.init(rawValue:)) ?? .openAICompat }
        set { defaults.set(newValue.rawValue, forKey: K.providerKind) }
    }

    public var claudeCLIPathOverride: String? {
        get {
            let v = defaults.string(forKey: K.cliPathOverride)
            return (v?.isEmpty ?? true) ? nil : v
        }
        set { defaults.set(newValue ?? "", forKey: K.cliPathOverride) }
    }

    public var claudeCLIModel: String {
        get { defaults.string(forKey: K.cliModel) ?? "sonnet" }   // spike 定案
        set { defaults.set(newValue, forKey: K.cliModel) }
    }

    /// 讀取防線（spec §5）：缺失／非數值／NaN／Inf／超出 [1,120] 一律回該 provider 預設值。
    private func readTimeout(_ key: String, default def: TimeInterval) -> TimeInterval {
        guard let v = defaults.object(forKey: key) as? Double, v.isFinite,
              Self.timeoutRange.contains(v) else { return def }
        return v
    }

    public var oaiPolishTimeout: TimeInterval {
        get { readTimeout(K.oaiPolishTimeout, default: 3.0) }
        set { defaults.set(newValue, forKey: K.oaiPolishTimeout) }
    }
    public var oaiEditTimeout: TimeInterval {
        get { readTimeout(K.oaiEditTimeout, default: 6.0) }
        set { defaults.set(newValue, forKey: K.oaiEditTimeout) }
    }
    public var cliPolishTimeout: TimeInterval {
        get { readTimeout(K.cliPolishTimeout, default: 20.0) }     // spike 定案（單句 ~5s、並行近序列 14.6s）
        set { defaults.set(newValue, forKey: K.cliPolishTimeout) }
    }
    public var cliEditTimeout: TimeInterval {
        get { readTimeout(K.cliEditTimeout, default: 20.0) }
        set { defaults.set(newValue, forKey: K.cliEditTimeout) }
    }

    public func providerTimeouts(for kind: ProviderKind) -> (polish: TimeInterval, edit: TimeInterval) {
        switch kind {
        case .openAICompat: return (oaiPolishTimeout, oaiEditTimeout)
        case .claudeCLI: return (cliPolishTimeout, cliEditTimeout)
        }
    }

    public func claudeCLIConfig() -> ClaudeCLIConfig {
        ClaudeCLIConfig(cliPathOverride: claudeCLIPathOverride, model: claudeCLIModel)
    }

    /// 設定頁「遠端」的主機清單（docs/remote.md）。只存連線參數，不存密碼或金鑰。
    /// 解不開（例如格式被手動改壞）就當成空清單，不讓 app 起不來。
    public var remoteHosts: [RemoteHost] {
        get {
            guard let data = defaults.data(forKey: K.remoteHosts) else { return [] }
            return (try? JSONDecoder().decode([RemoteHost].self, from: data)) ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: K.remoteHosts) }
    }

    // MARK: - 朗讀（設定 › 朗讀）

    public var ttsProviderKind: TTSProviderKind {
        get { defaults.string(forKey: K.ttsProviderKind).flatMap(TTSProviderKind.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: K.ttsProviderKind) }
    }

    /// 系統語音名稱（`say -v` 的值）；空字串＝系統預設
    public var ttsSystemVoice: String {
        get { defaults.string(forKey: K.ttsSystemVoice) ?? "" }
        set { defaults.set(newValue, forKey: K.ttsSystemVoice) }
    }

    public var ttsMiniMaxHost: String {
        get { defaults.string(forKey: K.ttsMiniMaxHost) ?? MiniMaxSpeechConfig.defaultHost }
        set { defaults.set(newValue, forKey: K.ttsMiniMaxHost) }
    }

    public var ttsMiniMaxModel: String {
        get { defaults.string(forKey: K.ttsMiniMaxModel) ?? MiniMaxSpeechConfig.defaultModel }
        set { defaults.set(newValue, forKey: K.ttsMiniMaxModel) }
    }

    public var ttsMiniMaxVoiceID: String {
        get { defaults.string(forKey: K.ttsMiniMaxVoiceID) ?? MiniMaxSpeechConfig.defaultVoiceID }
        set { defaults.set(newValue, forKey: K.ttsMiniMaxVoiceID) }
    }

    public var ttsMiniMaxSpeed: Double {
        get { readDouble(K.ttsMiniMaxSpeed, default: 1, in: 0.5...2) }
        set { defaults.set(newValue, forKey: K.ttsMiniMaxSpeed) }
    }

    public var ttsMiniMaxAPIKey: String? {
        get { try? secrets.get(forKey: Self.ttsMiniMaxAPIKeyKey) }
        set { storeSecret(newValue, forKey: Self.ttsMiniMaxAPIKeyKey) }
    }

    public var ttsOpenAIBaseURL: String {
        get { defaults.string(forKey: K.ttsOpenAIBaseURL) ?? OpenAISpeechConfig.defaultBaseURL }
        set { defaults.set(newValue, forKey: K.ttsOpenAIBaseURL) }
    }

    public var ttsOpenAIModel: String {
        get { defaults.string(forKey: K.ttsOpenAIModel) ?? OpenAISpeechConfig.defaultModel }
        set { defaults.set(newValue, forKey: K.ttsOpenAIModel) }
    }

    public var ttsOpenAIVoice: String {
        get { defaults.string(forKey: K.ttsOpenAIVoice) ?? OpenAISpeechConfig.defaultVoice }
        set { defaults.set(newValue, forKey: K.ttsOpenAIVoice) }
    }

    public var ttsOpenAISpeed: Double {
        get { readDouble(K.ttsOpenAISpeed, default: 1, in: 0.25...4) }
        set { defaults.set(newValue, forKey: K.ttsOpenAISpeed) }
    }

    /// 語氣說明（`instructions`）；空字串＝不送
    public var ttsOpenAIInstructions: String {
        get { defaults.string(forKey: K.ttsOpenAIInstructions) ?? "" }
        set { defaults.set(newValue, forKey: K.ttsOpenAIInstructions) }
    }

    public var ttsOpenAIAPIKey: String? {
        get { try? secrets.get(forKey: Self.ttsOpenAIAPIKeyKey) }
        set { storeSecret(newValue, forKey: Self.ttsOpenAIAPIKeyKey) }
    }

    /// 雲端每一段合成的逾時（秒），範圍同其他 provider 的逾時
    public var ttsRequestTimeout: TimeInterval {
        get { readTimeout(K.ttsRequestTimeout, default: 30) }
        set { defaults.set(newValue, forKey: K.ttsRequestTimeout) }
    }

    /// 一次朗讀要用的全部設定（朗讀時現取）
    public func speechConfiguration() -> SpeechConfiguration {
        let voice = ttsSystemVoice.trimmingCharacters(in: .whitespacesAndNewlines)
        return SpeechConfiguration(
            kind: ttsProviderKind,
            systemVoice: voice.isEmpty ? nil : voice,
            miniMax: MiniMaxSpeechConfig(host: ttsMiniMaxHost, apiKey: ttsMiniMaxAPIKey, model: ttsMiniMaxModel,
                                         voiceID: ttsMiniMaxVoiceID, speed: ttsMiniMaxSpeed),
            openAI: OpenAISpeechConfig(baseURL: ttsOpenAIBaseURL, apiKey: ttsOpenAIAPIKey, model: ttsOpenAIModel,
                                       voice: ttsOpenAIVoice, speed: ttsOpenAISpeed,
                                       instructions: ttsOpenAIInstructions),
            requestTimeout: ttsRequestTimeout)
    }

    /// 空字串＝刪掉（同 LLM／Whisper 的 key）
    private func storeSecret(_ value: String?, forKey key: String) {
        if let v = value, !v.isEmpty {
            try? secrets.set(v, forKey: key)
        } else {
            try? secrets.delete(forKey: key)
        }
    }
}
