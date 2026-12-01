import CoreGraphics
import SwiftUI
import SaymendCore

/// 隱私透明（規格 §4.9）：明列「哪些內容會送到哪個 LLM 端點」。
struct PrivacySettingsTab: View {
    let settings: AppSettings
    @State private var ocrMode: OCRContextMode
    /// 引擎在「一般」分頁切換，故本分頁的快照須於出現時重讀（spec §6.1）
    @State private var asrEngineKind: ASREngineKind

    init(settings: AppSettings) {
        self.settings = settings
        _ocrMode = State(initialValue: settings.ocrContextMode)
        _asrEngineKind = State(initialValue: settings.asrEngineKind)
    }

    var body: some View {
        Form {
            Section("資料流向") {
                switch asrEngineKind {
                case .speechAnalyzer:
                    LabeledContent("語音辨識", value: "本機（Apple SpeechAnalyzer），不出機器")
                case .whisperRemote:
                    LabeledContent("語音辨識",
                                   value: "遠端（Whisper 端點 \(settings.whisperBaseURLString)）——聽寫音訊會上傳")
                    Text("音訊含聲紋與環境聲，敏感度高於文字。請確認端點可信（自架端點的音訊不出區網）。")
                        .font(.caption).foregroundStyle(.orange)
                    Text("詞彙表也會以偏置提示（bias prompt）明文送到此 Whisper 端點協助辨識，不僅送往下方的 LLM 端點。")
                        .font(.caption).foregroundStyle(.orange)
                case .whisperLocal:
                    LabeledContent("語音辨識", value: "本機（WhisperKit），不出機器")
                }
                LabeledContent("LLM 端點", value: settings.llmBaseURLString)
                LabeledContent("送出的內容", value: "轉錄文字、本次聽寫的全文／選取文字、游標前後文、OCR 螢幕參考、詞彙表、前景 App 名稱、你的自訂規則與 per-app 追加規則")
                Text("使用本地端點（Ollama／LM Studio／MLX）時，以上內容皆不出機器。")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("朗讀", value: Self.speechDestination(settings))
            }
            Section("錄音") {
                LabeledContent("錄音檔", value: "不儲存（預設且目前無此功能）")
            }
            Section("OCR 螢幕語境") {
                Picker("OCR 螢幕語境", selection: $ocrMode) {
                    ForEach(OCRContextMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                Text(Self.modeDescription(ocrMode))
                    .font(.caption).foregroundStyle(ocrMode == .always ? .orange : .secondary)
                LabeledContent("螢幕錄製權限",
                               value: CGPreflightScreenCaptureAccess() ? "已授權" : "未授權（需於系統設定開啟後才能實際截圖）")
                if ocrMode != .off, !CGPreflightScreenCaptureAccess() {
                    Text("已開啟，但尚未取得螢幕錄製權限——目前不會截圖。")
                        .font(.caption).foregroundStyle(.orange)
                    Button("請求螢幕錄製權限…") {
                        // 顯式 opt-in 才請求（原「只查不問」是自動備援時代的設計；改成使用者開關後，
                        // 明確開啟即應可授權）。首次會跳系統對話框並把本 App 加入螢幕錄製清單；
                        // 授權後需重啟 App 權限才對 ScreenCaptureKit 生效。
                        _ = CGRequestScreenCaptureAccess()
                    }
                    Text("授權後請重新啟動 Saymend，權限才會生效。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("預設關閉。截圖範圍為聚焦欄位附近的小區域畫面，安全欄位一律不截。OCR 由 Vision 於本機執行；截圖不落地、辨識文字僅作當次 LLM 語境、不留歷史。截圖範圍是螢幕可見畫面——若鄰近有其他 App 視窗露出，其可見文字可能一併入鏡。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("密碼欄位") {
                Text("安全輸入欄位一律拒絕聽寫：不錄音、不送 LLM、不留歷史、不觸發 OCR 與剪貼簿備援。")
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
        .padding()
        .onChange(of: ocrMode) { _, v in settings.ocrContextMode = v }
        .onAppear { asrEngineKind = settings.asrEngineKind }
    }

    /// 各模式的說明文字（何時截圖）
    /// 朗讀的文字送到哪裡（設定 › 朗讀）
    static func speechDestination(_ settings: AppSettings) -> String {
        switch settings.ttsProviderKind {
        case .system: return "本機（macOS say），不出機器"
        case .minimax: return "MiniMax（\(settings.ttsMiniMaxHost)）——朗讀的文字會上傳"
        case .openAICompat: return "OpenAI compatible（\(settings.ttsOpenAIBaseURL)）——朗讀的文字會上傳"
        }
    }

    private static func modeDescription(_ mode: OCRContextMode) -> String {
        switch mode {
        case .off:
            return "不截圖。"
        case .fallback:
            return "僅在輔助使用讀不到游標前後文時，才截圖補語境。"
        case .always:
            return "每次聽寫都截圖，即使輔助使用已讀到前後文——可補上欄位以外的可見文字（如聊天視窗上方的訊息），但截圖次數與送給 LLM 的內容都會增加。"
        }
    }
}
