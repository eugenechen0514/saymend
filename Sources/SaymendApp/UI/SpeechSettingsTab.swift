import SwiftUI
import SaymendCore

/// 設定頁「朗讀」：選文字轉語音的 provider（系統語音／MiniMax／OpenAI compatible）與各自的參數，並可試聽。
/// saymend-voice 的朗讀、遠端主機的 `say`、`saymend say` 都用這裡的設定。
/// AppSettings 非 ObservableObject，故以 @State 快照＋onChange 寫回（同其他分頁）。
struct SpeechSettingsTab: View {
    let settings: AppSettings
    /// nil＝預覽態，試聽停用
    let speech: SpeechService?

    @State private var kind: TTSProviderKind
    @State private var systemVoice: String
    @State private var systemVoices: [SystemVoice] = []
    @State private var timeout: Double
    // MiniMax
    @State private var mmHost: String
    @State private var mmKey: String
    @State private var mmModel: String
    @State private var mmVoice: String
    @State private var mmSpeed: Double
    @State private var mmVoices: [MiniMaxVoice] = []
    @State private var mmVoicesStatus: String?
    @State private var mmVoicesLoading = false
    // OpenAI compatible
    @State private var oaBaseURL: String
    @State private var oaKey: String
    @State private var oaModel: String
    @State private var oaVoice: String
    @State private var oaSpeed: Double
    @State private var oaInstructions: String
    @State private var oaModels: [SpeechModelInfo] = []
    @State private var oaModelsStatus: String?
    @State private var oaModelsLoading = false
    // 試聽
    @State private var sample = "這是 Saymend 的朗讀測試。Hello, this is a voice preview."
    @State private var previewTask: Task<Void, Never>?
    @State private var previewStatus: PreviewStatus?

    enum PreviewStatus: Equatable {
        case playing
        case done(String)
        case failed(String)
    }

    init(settings: AppSettings, speech: SpeechService?) {
        self.settings = settings
        self.speech = speech
        _kind = State(initialValue: settings.ttsProviderKind)
        _systemVoice = State(initialValue: settings.ttsSystemVoice)
        _timeout = State(initialValue: settings.ttsRequestTimeout)
        _mmHost = State(initialValue: settings.ttsMiniMaxHost)
        _mmKey = State(initialValue: settings.ttsMiniMaxAPIKey ?? "")
        _mmModel = State(initialValue: settings.ttsMiniMaxModel)
        _mmVoice = State(initialValue: settings.ttsMiniMaxVoiceID)
        _mmSpeed = State(initialValue: settings.ttsMiniMaxSpeed)
        _oaBaseURL = State(initialValue: settings.ttsOpenAIBaseURL)
        _oaKey = State(initialValue: settings.ttsOpenAIAPIKey ?? "")
        _oaModel = State(initialValue: settings.ttsOpenAIModel)
        _oaVoice = State(initialValue: settings.ttsOpenAIVoice)
        _oaSpeed = State(initialValue: settings.ttsOpenAISpeed)
        _oaInstructions = State(initialValue: settings.ttsOpenAIInstructions)
    }

    var body: some View {
        formWithMiniMaxWriteBack
            .onChange(of: oaBaseURL) { _, v in settings.ttsOpenAIBaseURL = v }
            .onChange(of: oaKey) { _, v in settings.ttsOpenAIAPIKey = v.isEmpty ? nil : v }
            .onChange(of: oaModel) { _, v in
                settings.ttsOpenAIModel = v
                // 清單裡的模型有列支援的語音：目前的語音不在裡面就換成第一個（用錯語音服務會回 400）
                if let voices = oaModels.first(where: { $0.id == v })?.voices, !voices.isEmpty, !voices.contains(oaVoice) {
                    oaVoice = voices[0]
                }
            }
            .onChange(of: oaVoice) { _, v in settings.ttsOpenAIVoice = v }
            .onChange(of: oaSpeed) { _, v in settings.ttsOpenAISpeed = v }
            .onChange(of: oaInstructions) { _, v in settings.ttsOpenAIInstructions = v }
            .onDisappear { previewTask?.cancel() }
    }

    /// 寫回拆成兩層：全部串在同一條 modifier 鏈上會讓 SwiftUI 型別檢查器超時（同「一般」分頁）
    private var formWithMiniMaxWriteBack: some View {
        form
            .onChange(of: kind) { _, v in
                settings.ttsProviderKind = v
                previewStatus = nil
            }
            .onChange(of: systemVoice) { _, v in settings.ttsSystemVoice = v }
            .onChange(of: timeout) { _, v in settings.ttsRequestTimeout = v }
            .onChange(of: mmHost) { _, v in settings.ttsMiniMaxHost = v }
            .onChange(of: mmKey) { _, v in settings.ttsMiniMaxAPIKey = v.isEmpty ? nil : v }
            .onChange(of: mmModel) { _, v in settings.ttsMiniMaxModel = v }
            .onChange(of: mmVoice) { _, v in settings.ttsMiniMaxVoiceID = v }
            .onChange(of: mmSpeed) { _, v in settings.ttsMiniMaxSpeed = v }
    }

    private var form: some View {
        Form {
            providerSection
            switch kind {
            case .system: systemSection
            case .minimax: miniMaxSection
            case .openAICompat: openAISection
            }
            previewSection
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding()
        .task { await loadSystemVoices() }
    }

    // MARK: - provider

    @ViewBuilder private var providerSection: some View {
        Section("朗讀") {
            // radioGroup 而非 segmented：segmented 在這個視窗會跑版（PR #89）
            Picker("Provider", selection: $kind) {
                ForEach(TTSProviderKind.allCases, id: \.self) { k in
                    Text(k.displayName).tag(k)
                }
            }
            .pickerStyle(.radioGroup)
            Text("saymend-voice 的朗讀、遠端主機的 say、saymend say 指令都用這裡的設定。")
                .font(.caption).foregroundStyle(.secondary)
            if kind.isCloud {
                Text("朗讀的文字會送到 \(kind.shortName)。失敗（斷網、餘額不足、API key 錯）時改用系統語音唸完，並在 HUD 提示原因。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    // MARK: - 系統語音

    @ViewBuilder private var systemSection: some View {
        Section("系統語音") {
            Picker("語音", selection: $systemVoice) {
                Text("系統預設").tag("")
                // 存著的語音不在清單裡（被移除、清單還沒載完）也要有對應的 tag，Picker 才顯示得出來
                if !systemVoice.isEmpty, !systemVoices.contains(where: { $0.name == systemVoice }) {
                    Text(systemVoice).tag(systemVoice)
                }
                ForEach(systemVoices) { v in
                    Text("\(v.name)　\(v.locale)").tag(v.name)
                }
            }
            Text("呼叫端指定語音時（例如 saymend-voice 的 /saymend voice），以呼叫端的為準。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - MiniMax

    @ViewBuilder private var miniMaxSection: some View {
        Section("MiniMax") {
            SecureField("API Key（存於 Keychain）", text: $mmKey)
            TextField("Host", text: $mmHost, prompt: Text(MiniMaxSpeechConfig.defaultHost))
            HStack {
                TextField("模型", text: $mmModel, prompt: Text(MiniMaxSpeechConfig.defaultModel))
                Menu("常用") {
                    ForEach(MiniMaxSpeechConfig.knownModels, id: \.self) { m in
                        Button(m) { mmModel = m }
                    }
                }
                .fixedSize()
            }
            TextField("語音（voice_id）", text: $mmVoice, prompt: Text(MiniMaxSpeechConfig.defaultVoiceID))
            if !mmVoices.isEmpty {
                Picker("語音清單", selection: $mmVoice) {
                    if !mmVoices.contains(where: { $0.id == mmVoice }) {
                        Text(mmVoice.isEmpty ? "（未選）" : mmVoice).tag(mmVoice)
                    }
                    ForEach(mmVoices) { v in
                        Text(v.label).tag(v.id)
                    }
                }
            }
            HStack {
                Button(mmVoicesLoading ? "載入中…" : "載入語音清單") { loadMiniMaxVoices() }
                    .disabled(mmVoicesLoading || mmKey.isEmpty)
                if let mmVoicesStatus {
                    Text(mmVoicesStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
            speedSlider($mmSpeed, range: MiniMaxSpeechConfig.speedRange, step: 0.1)
            timeoutStepper
            Text("型號：turbo 較快、hd 音質較好。國際版 host 是 api.minimax.io（美西可用 api-uw.minimax.io）。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - OpenAI compatible

    @ViewBuilder private var openAISection: some View {
        Section("OpenAI compatible") {
            HStack {
                TextField("Base URL", text: $oaBaseURL, prompt: Text(OpenAISpeechConfig.defaultBaseURL))
                Menu("填入") {
                    Button("OpenAI") { oaBaseURL = "https://api.openai.com/v1" }
                    Button("OpenRouter") { oaBaseURL = "https://openrouter.ai/api/v1" }
                }
                .fixedSize()
            }
            SecureField("API Key（存於 Keychain；本地端點可留空）", text: $oaKey)
            TextField("模型", text: $oaModel, prompt: Text(OpenAISpeechConfig.defaultModel))
            if !oaModels.isEmpty {
                Picker("模型清單", selection: $oaModel) {
                    if !oaModels.contains(where: { $0.id == oaModel }) {
                        Text(oaModel.isEmpty ? "（未選）" : oaModel).tag(oaModel)
                    }
                    ForEach(oaModels) { m in
                        Text(m.id).tag(m.id)
                    }
                }
            }
            HStack {
                Button(oaModelsLoading ? "載入中…" : "載入模型清單") { loadOpenAIModels() }
                    .disabled(oaModelsLoading)
                if let oaModelsStatus {
                    Text(oaModelsStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
            TextField("語音", text: $oaVoice, prompt: Text(OpenAISpeechConfig.defaultVoice))
            if let voices = oaModels.first(where: { $0.id == oaModel })?.voices, !voices.isEmpty {
                Picker("語音清單", selection: $oaVoice) {
                    if !voices.contains(oaVoice) {
                        Text(oaVoice.isEmpty ? "（未選）" : oaVoice).tag(oaVoice)
                    }
                    ForEach(voices, id: \.self) { v in
                        Text(v).tag(v)
                    }
                }
            }
            TextField("語氣說明（選填，instructions）", text: $oaInstructions)
            speedSlider($oaSpeed, range: OpenAISpeechConfig.speedRange, step: 0.25)
            timeoutStepper
            Text("送 POST {Base URL}/audio/speech，先要 mp3；模型只給 wav 時自動改要 wav。每個模型支援的語音不同（OpenRouter 的模型清單會列出來），用錯會回 HTTP 400。語速 1.0 時不送 speed 欄位。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func speedSlider(_ value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        LabeledContent("語速 \(String(format: "%.2f", value.wrappedValue))") {
            Slider(value: value, in: range, step: step) {
                EmptyView()
            } minimumValueLabel: {
                Text(String(format: "%g", range.lowerBound)).font(.caption)
            } maximumValueLabel: {
                Text(String(format: "%g", range.upperBound)).font(.caption)
            }
        }
    }

    private var timeoutStepper: some View {
        Stepper("每段合成逾時：\(Int(timeout)) 秒", value: $timeout, in: 5...120, step: 5)
    }

    // MARK: - 試聽

    @ViewBuilder private var previewSection: some View {
        Section("試聽") {
            TextField("文字", text: $sample, axis: .vertical)
                .lineLimit(1...3)
            HStack {
                if previewStatus == .playing {
                    Button("停止") { previewTask?.cancel() }
                } else {
                    Button("試聽") { startPreview() }
                        .disabled(speech == nil || sample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                previewStatusView
            }
            Text("試聽不會改用系統語音，失敗時直接顯示原因，方便檢查設定。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var previewStatusView: some View {
        switch previewStatus {
        case .playing?:
            ProgressView().controlSize(.small)
            Text("朗讀中…").font(.caption).foregroundStyle(.secondary)
        case .done(let message)?:
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .failed(let message)?:
            Label(message, systemImage: "xmark.octagon.fill")
                .font(.caption).foregroundStyle(.red)
                .textSelection(.enabled)
        case nil:
            EmptyView()
        }
    }

    private func startPreview() {
        guard let speech else { return }
        previewTask?.cancel()
        previewStatus = .playing
        let request = SpeakRequest(text: sample, allowFallback: false, providerOverride: kind)
        let provider = kind
        previewTask = Task {
            do {
                _ = try await speech.speak(request)
                previewStatus = .done("\(provider.shortName) 朗讀完成")
            } catch is CancellationError {
                previewStatus = nil
            } catch {
                previewStatus = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: - 清單載入

    private func loadSystemVoices() async {
        guard systemVoices.isEmpty else { return }
        let voices = await Task.detached { SystemVoiceCatalog.load() }.value
        systemVoices = voices.sorted { a, b in
            let ra = Self.localeRank(a.locale), rb = Self.localeRank(b.locale)
            if ra != rb { return ra < rb }
            if a.locale != b.locale { return a.locale < b.locale }
            return a.name < b.name
        }
    }

    /// 中文、英文排前面，其他照語系排
    private static func localeRank(_ locale: String) -> Int {
        if locale == "zh_TW" { return 0 }
        if locale.hasPrefix("zh") { return 1 }
        if locale.hasPrefix("en") { return 2 }
        return 3
    }

    private func loadOpenAIModels() {
        oaModelsLoading = true
        oaModelsStatus = nil
        let config = OpenAISpeechConfig(baseURL: oaBaseURL, apiKey: oaKey, model: oaModel, voice: oaVoice)
        Task {
            do {
                let models = try await OpenAISpeechModelCatalog.fetch(config: config)
                oaModels = models
                oaModelsStatus = models.isEmpty ? "清單是空的" : "共 \(models.count) 個模型"
            } catch {
                oaModelsStatus = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            oaModelsLoading = false
        }
    }

    private func loadMiniMaxVoices() {
        mmVoicesLoading = true
        mmVoicesStatus = nil
        let config = MiniMaxSpeechConfig(host: mmHost, apiKey: mmKey, model: mmModel, voiceID: mmVoice, speed: mmSpeed)
        Task {
            do {
                let voices = try await MiniMaxVoiceCatalog.fetch(config: config)
                mmVoices = voices
                mmVoicesStatus = voices.isEmpty ? "清單是空的" : "共 \(voices.count) 個語音"
            } catch {
                mmVoicesStatus = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            mmVoicesLoading = false
        }
    }
}
