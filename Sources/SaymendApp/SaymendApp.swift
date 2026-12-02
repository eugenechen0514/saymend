import AppKit
import ApplicationServices
import AVFoundation
import OSLog
import SwiftUI
import SaymendControl
import SaymendCore

@main
struct SaymendApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra("Saymend", systemImage: "mic.fill") {
            MenuContent(delegate: delegate)
        }
        Settings {
            SettingsView(settings: delegate.settings, vocab: delegate.vocabStore,
                        history: delegate.historyStore, coreModes: delegate.coreModeStore,
                        detector: delegate.claudeCLIDetector,
                        tester: delegate.providerTester,
                        whisperLocalPreload: delegate.preloadWhisperLocal,
                        whisperLocalUnload: delegate.unloadWhisperLocal,
                        whisperLocalState: { await delegate.whisperLocalState() },
                        whisperLocalProgress: { await delegate.whisperLocalProgress() },
                        whisperLocalLastLoad: { await delegate.whisperLocalLastLoad() },
                        remote: delegate.remoteManager,
                        speech: delegate.speechService,
                        audioCatalog: delegate.audioCatalog)
        }
    }
}


@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let settings = AppSettings()
    @Published var statusLine = "待機"
    /// 核心模式狀態版本號：session/default/per-app 綁定改動時遞增。這些狀態存在
    /// AppSettings／FileAppProfileStore（皆非 ObservableObject），SwiftUI 無從得知
    /// 何時該重建選單。改模式的動作一律走 delegate 方法並 bump 此值，讓觀察 delegate
    /// 的 MenuBarExtra 內容在「使用者真的改了模式」時重建一次（而非靠 0.25s tick 狂重建
    /// ——那正是子選單閃退的成因），使勾勾反映最新的解析結果。
    @Published private(set) var coreModeMenuToken = 0
    /// 選單「最近救援」（issue #71）：只在救援發生時更新一次，不隨 tick 重建選單（理由同上）。
    @Published private(set) var recentRescues: [ClipboardChannel.RecentRescue] = []

    private(set) var controller: DictationController!
    /// CLI 來源的聽寫（`saymend dictate`）與本機控制介面（docs/control-interface.md）
    private var cliDictation: CLIDictationController!
    private var controlService: ControlService!
    private var controlServer: ControlServer?
    private static let controlLog = Logger(subsystem: "io.saymend.app", category: "control")
    private let hud = HUDWindowController()
    private let overlay = OverlayWindowController()
    private var feedbackCoordinator: FeedbackCoordinator!
    private var hotkeyMonitor: HotkeyMonitor!
    private var tickTask: Task<Void, Never>?
    /// 收音（輸入裝置 spec §5.5–§5.7）。lazy：要用到 audioCatalog；第一次用到是在 applicationDidFinishLaunching。
    private lazy var audio = AudioCapture(settings: settings, catalog: audioCatalog)
    private let keystroke = KeystrokeInserter()

    // M4 持久層：Task 12/13 的設定 UI 分頁讀這些（詞彙表／profile／歷史）。
    // 一律屬性初始化、不放 didFinishLaunching：SwiftUI 的 Settings scene body 在啟動時
    // 就會求值（早於 didFinishLaunching），IUO 延遲初始化會讓 SettingsView 抓到 nil 快照、
    // 整頁停用（實機驗收 finding）。目錄由 App 注入，Core 只吃 URL。
    private static let supportDir: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Saymend", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    /// 輸入裝置清單與選擇（輸入裝置 spec §5.2）。lazy 的理由同 remoteManager：Settings scene 在啟動時就會求值。
    /// `applicationDidFinishLaunching` 一開始就碰它一次，讓冷啟動的裝置列舉發生在啟動時，而不是第一次按熱鍵時。
    private(set) lazy var audioCatalog = AudioDeviceCatalog(settings: settings)
    /// 遠端橋接（docs/remote.md）。lazy：Settings scene 在啟動時就求值，要拿得到它；控制介面起來後才 attach。
    /// 每台主機的本機 socket 放在 supportDir/remote/（0700），client 檔隨 app 發佈在 Resources/remote/。
    private(set) lazy var remoteManager = RemoteBridgeManager(
        settings: settings,
        socketDirectory: AppDelegate.supportDir.appendingPathComponent("remote", isDirectory: true),
        clientScriptURL: Bundle.main.url(forResource: "saymend_remote", withExtension: "py", subdirectory: "remote"),
        appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
        runner: SSHRunner(environment: SSHRunner.environmentForGUIApp()))
    /// 朗讀（設定 › 朗讀）：`saymend say`、遠端的 `say`、設定頁的試聽共用。lazy 的理由同 remoteManager。
    /// 雲端失敗、改用系統語音時，在 HUD 提示原因（同一原因 60 秒內只提示一次）。
    private(set) lazy var speechService = SpeechService(
        configuration: { [settings] in settings.speechConfiguration() },
        onFallback: { [weak self] reason in
            Task { @MainActor in self?.presentSpeechFallback(reason) }
        })
    private let speechFallbackGate = FallbackNoticeGate()
    /// controller 與 FeedbackCoordinator 共用的 HUD 仲裁器；朗讀的退回提示、熱鍵的麥克風權限提示也走它（不蓋掉救援提示）
    private var arbitratedHUD: HUDArbiter?
    let vocabStore = FileVocabStore(fileURL: AppDelegate.supportDir.appendingPathComponent("vocab.json"))
    let profileStore = FileAppProfileStore(fileURL: AppDelegate.supportDir.appendingPathComponent("profiles.json"))
    let historyStore = try? GRDBHistoryStore.onDisk(directory: AppDelegate.supportDir)
    // M5 新增：一律屬性初始化、不放 didFinishLaunching——SwiftUI Settings scene body
    // 在啟動時即求值，早於 didFinishLaunching（M4 驗收踩過的坑，commit 13ad337）。
    let coreModeStore = FileCoreModeStore(fileURL: AppDelegate.supportDir.appendingPathComponent("core_modes.json"))
    let coreModeResolver = CoreModeResolver()
    private let ocrReader = OCRContextReader()
    /// ClaudeCLI 偵測器：設定 UI（Task 8）與 provider 共用同一實例＝共享 (path, mtime) 快取（spec §4.1）。
    let claudeCLIDetector = ClaudeCLIDetector.live()
    /// 測試按鈕用 tester（M7 §5）：與聽寫 provider 分實例（不搶 CLI slot），detector 共用（快取共享）
    lazy var providerTester: ProviderTester = {
        let oai = OpenAICompatProvider(configProvider: { [settings] in settings.openAIConfig() })
        let cli = ClaudeCLIProvider(
            configProvider: { [settings] in settings.claudeCLIConfig() },
            detect: { [claudeCLIDetector] override in await claudeCLIDetector.detect(override: override) })
        return ProviderTester(provider: ProviderRouter(openAICompat: oai, claudeCLI: cli))
    }()
    /// 本機 WhisperKit 引擎（M9 §6）：**必須是 AppDelegate 屬性**（非 didFinishLaunching 區域變數），
    /// SwiftUI 的 Settings scene body 才捕捉得到同一實例來預載。用 lazy var 讓它能捕捉 settings
    /// （屬性初始化器不可 reference 其他屬性）。
    lazy var whisperLocalEngine = WhisperKitEngine(
        transcriber: WhisperKitTranscriber(),
        configProvider: { [settings] in settings.whisperLocalConfig() },
        // 每次聽寫現讀（issue #15）：設定改完下一句就生效，不做啟動快照
        optionsProvider: { [settings] in settings.whisperStreamingOptions() })

    /// 前一次預載：換模型時取消它（best-effort）。連點多個模型時不讓過期的預載繼續佔載入排隊。
    private var whisperLocalPreloadTask: Task<Void, Never>?

    /// 背景預載目前選定的本機模型（切到本機引擎／換模型時呼叫），讓第一句不必等 3GB 載入。
    /// 走 selection 入口（issue #35）：選回已載入的模型時，先前換選留下的在途載入完成後不會把它淘汰。
    func preloadWhisperLocal() {
        whisperLocalPreloadTask?.cancel()
        whisperLocalPreloadTask = Task { [whisperLocalEngine] in await whisperLocalEngine.preloadSelection() }
    }

    /// 卸載本機模型，釋放記憶體（設定頁「卸載」）。先停掉在途預載，免得剛卸載又被載回來。
    func unloadWhisperLocal() {
        whisperLocalPreloadTask?.cancel()
        whisperLocalPreloadTask = nil
        Task { [whisperLocalEngine] in await whisperLocalEngine.unload() }
    }

    /// 設定頁輪詢用：目前選定模型的載入狀態。
    func whisperLocalState() async -> ModelLoadState {
        await whisperLocalEngine.state()
    }

    /// 設定頁輪詢用：這一趟載入的階段進度（issue #17）。給不出來就 nil，UI 退回純碼表。
    func whisperLocalProgress() async -> ModelLoadProgress? {
        await whisperLocalEngine.loadProgress()
    }

    /// 設定頁輪詢用：目前選定模型上次載入花了多久（issue #17）。
    func whisperLocalLastLoad() async -> CompletedLoad? {
        await whisperLocalEngine.lastLoad()
    }

    /// 選單「最近救援」點選（issue #71）：把那一輪的救援全文複製回剪貼簿。
    /// 不比照歷史分頁先確認「會蓋掉剪貼簿裡的救援」：那份救援自己也在這個清單裡，蓋掉了還能再點回來。
    func copyRecentRescue(_ rescue: ClipboardChannel.RecentRescue) {
        ClipboardChannel.general.copyForUser(rescue.text)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 輸入裝置清單：在啟動時就列舉一次（冷啟動約 0.3 秒），第一次按熱鍵才不會付這個成本
        _ = audioCatalog

        // AX 訊息 timeout（issue #37）：必須在任何 AX 呼叫之前設定。對 system-wide element 設一次
        // ＝本行程之後送出的所有 AX 訊息都吃 0.2s 上限，目標 App 卡住時不會連帶拖住掛在 main run loop
        // 上的熱鍵與 Esc。設失敗只代表沿用系統預設 timeout（功能不受影響），已在函式內留 log。
        AXMessagingTimeout.applyGlobally()

        // 輔助功能權限：沒有就跳系統提示（熱鍵與鍵入都靠它）
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        historyStore?.purge(olderThanDays: settings.historyRetentionDays)   // 啟動時清過期（規格 §4.9）

        // 欄位 identity registry（issue #43／#44）：reader、inserter、feedback 三方共用，同一元素同一 token
        let axRegistry = AXFieldRegistry()
        let axInserter = AXInserter(registry: axRegistry)
        let axReader = AXFieldReader(profiles: profileStore, registry: axRegistry)
        // 寫入前的焦點閘門（issue #37）：coordinator 比 controller 早建，所以閘門只能捕捉 reader。
        // sessionIdentity 由 coordinator 自己（beginSession 記下的那個）帶進來。
        // reader 不在＝沒有 AX 可問，回 .unknown＝照常上屏（issue #21）。
        let coordinator = InsertionCoordinator(keystroke: keystroke, paste: PasteInserter(),
                                               rangeReplacer: axInserter,
                                               fieldGate: { [weak axReader] identity in
                                                   axReader?.fieldGate(sessionIdentity: identity) ?? .unknown
                                               },
                                               // 保險絲（issue #37）：CFEqual 誤判率未知，關掉才有出口。
                                               // 只影響 `.different`；密碼欄位的保護由 coordinator 硬寫死。
                                               gateEnabled: { [settings] in settings.rawAppendGateEnabled })
        let provider = OpenAICompatProvider(configProvider: { [settings] in settings.openAIConfig() })
        // ClaudeCLI（spec §4）：偵測器 UI 與 provider 共用（快取共享）；config 每次呼叫讀取即時生效
        let cliProvider = ClaudeCLIProvider(
            configProvider: { [settings] in settings.claudeCLIConfig() },
            detect: { [claudeCLIDetector] override in await claudeCLIDetector.detect(override: override) })
        let router = ProviderRouter(openAICompat: provider, claudeCLI: cliProvider)
        // 簡繁保險絲初始化失敗不得無聲吞掉（規格 §5.1）：一次性 HUD 通知後以無保險絲模式續行。
        // apply() 本身不會 throw，init 是唯一失敗點。
        let traditionalize: TraditionalizeGuard?
        do {
            traditionalize = try TraditionalizeGuard()
        } catch {
            traditionalize = nil
            hud.present(.notice("簡繁保險絲初始化失敗，zh-TW 輸出可能殘留簡體"))
        }
        // ASR 引擎帶詞彙偏置（規格 §4.8）。與 prompt 第 6 層同受 profile.vocabEnabled 節制
        // （規格 §4.4：特定 App 停用詞彙表以 profile 功能開關實現——兩路注入都要管，終審 finding）。
        let speechAnalyzerEngine = SpeechAnalyzerEngine()
        let whisperEngine = WhisperRemoteEngine(
            configProvider: { [settings] in settings.whisperConfig() })   // 每次呼叫讀取＝設定即時生效
        let asrEngine = ASREngineRouter(
            speechAnalyzer: speechAnalyzerEngine,
            whisperRemote: whisperEngine,
            whisperLocal: whisperLocalEngine,                             // AppDelegate lazy 屬性
            kindProvider: { [settings] in settings.asrEngineKind })       // start 時單一快照
        // 啟動即預載：本次啟動就選在本機引擎時，先把模型載進來
        if settings.asrEngineKind == .whisperLocal { preloadWhisperLocal() }
        // 偏置設在 router 上，由它轉發給當下選定的引擎（兩個引擎吃同一個詞彙表來源）
        asrEngine.contextualStrings = { [vocabStore, profileStore] in
            if let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
               profileStore.profile(for: bundle).vocabEnabled == false {
                return []
            }
            return vocabStore.all().map(\.phrase)
        }

        // prompt 輸入單一快照（規格 §3.5）：同一次呼叫內只讀一次 frontmostApplication 與 profile，
        // language / sources / mode 三者由同一個 bundle+profile 衍生——torn read 在構造上不可能發生。
        // 標 @MainActor：讀 vocabStore／profileStore／coreModeStore／settings 並碰 NSWorkspace 前景 App；
        // IntentService 會在單一 MainActor.run 內呼叫本 closure。
        let promptInputs: @MainActor () -> PromptInputs = {
            [settings, profileStore, vocabStore, coreModeStore, coreModeResolver] in
            // ① 只讀一次
            let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let profile = bundle.map { profileStore.profile(for: $0) }

            // ② 語系解析（M4 設計裁決 4）：session 覆蓋 > profile 固定 > 全域
            let language: OutputLanguage = {
                if let override = settings.sessionLanguageOverride { return override }
                if let fixed = profile?.fixedLanguage { return fixed }
                return settings.outputLanguage
            }()

            // ③ prompt 3-6 層來源（M4 既有）
            let sources = PromptLayerSources(
                styleOverride: settings.styleRulesOverride,
                customPrompt: settings.customSystemPrompt.isEmpty ? nil : settings.customSystemPrompt,
                appPrompt: profile?.extraPrompt,
                vocab: (profile?.vocabEnabled ?? true) ? vocabStore.all() : [])

            // ④ 核心模式解析（M5 §3.1）：session > per-app > 全域 > 內建預設
            let mode = coreModeResolver.resolve(
                sessionModeID: settings.sessionCoreModeID,
                appModeID: profile?.coreModeID,
                defaultModeID: settings.defaultCoreModeID,
                availableModes: PromptAssembler.builtinCoreModes + coreModeStore.allUserModes())

            // ⑤ provider 選擇與 timeout（spec §5）：與 language/sources/mode 同一快照
            let kind = settings.providerKind
            let t = settings.providerTimeouts(for: kind)
            return PromptInputs(language: language, sources: sources, mode: mode,
                                providerKind: kind, polishTimeout: t.polish, editTimeout: t.edit)
        }
        let intentService = IntentService(
            provider: router,
            traditionalize: traditionalize,
            inputs: promptInputs,
            promptBudget: PromptBudget.productionDefault())   // Debug 可由 E2E env 注入；Release 恆為預設
        // 救援提示的最短顯示保證（issue #61）：controller 與 FeedbackCoordinator 共用**同一個** arbiter，
        // 兩邊的 present 才會被同一個保護期仲裁（FeedbackCoordinator 的 `.diff` 不再繞過）。
        // 啟動期的 notice、`updateLevel`／`onUndoTap`／`containsScreenPoint`（不在 protocol 裡）照舊用具體的 `hud`。
        let arbitratedHUD = HUDArbiter(inner: hud)
        self.arbitratedHUD = arbitratedHUD
        // 錄音期間的焦點變更監看（issue #70）：焦點在兩個暫時文字之間進出密碼欄時，事件驅動的閘門看不到，
        // 只有 AX 的 focus-changed 通知看得到。判定與 reader 共用同一個 #59 三態。
        let focusWatcher = AXFocusWatcher(security: { [axReader] element in axReader.focusSecurity(of: element) })
        feedbackCoordinator = FeedbackCoordinator(overlay: overlay, hud: arbitratedHUD, profiles: profileStore,
                                                  registry: axRegistry)
        controller = DictationController(
            audio: audio,
            asr: asrEngine,
            coordinator: coordinator,
            intent: intentService,
            hud: arbitratedHUD,
            settings: settings,
            clipboardRescue: { [weak self] text, round in
                // 鐵律最後手段：原文進剪貼簿。走 ClipboardChannel（issue #42）：撞上在途 paste 先等它收尾，
                // 落地後 paste 的還原不會再把它洗掉。round＝Core 給的 session 世代，只有同一輪才串接。
                // 回傳值（issue #71）讓 Core 在覆寫上一輪救援時於提示註明；選單的最近救援同步更新。
                let outcome = ClipboardChannel.general.rescue(text, round: round)
                self?.recentRescues = ClipboardChannel.general.recentRescues
                return outcome
            },
            fieldReader: axReader,
            feedback: feedbackCoordinator,
            history: historyStore,
            contextOCR: { [ocrReader, settings] in
                // 何時截圖由 DictationController 依 `ocrContextMode` 決定；這裡再鎖一道：
                // 模式為關閉時連截圖都不嘗試（隱私的第二道閘，防 controller 端判斷出錯）。
                guard settings.ocrContextMode != .off else { return nil }
                return await ocrReader.captureText()
            },
            focusWatcher: focusWatcher
        )
        // 本機控制介面（`saymend` CLI）。CLI 聽寫與熱鍵聽寫共用麥克風、辨識引擎與 HUD——兩者互斥，
        // 由 `yieldForExternalCapture` 與下方熱鍵／Esc 的分流保證。結果只回給呼叫端，不經 InsertionCoordinator。
        startControlInterface(asr: asrEngine, hud: arbitratedHUD, intentService: intentService,
                              traditionalize: traditionalize)

        // 插入層備援診斷（issue #1）：主 inserter 失敗、備援救回時補一筆歷史事件。
        // 插入一律發生在 controller 的 MainActor 上，故直接轉呼叫。
        coordinator.onInserterFallback = { [weak self] kind in
            self?.controller.noteInserterFallback(kind)
        }

        audio.levelHandler = { [weak self] level in self?.hud.updateLevel(level) }
        // 輸入裝置的備援字樣（輸入裝置 spec §6.3）：比照音量，不經 HUD 仲裁；只在收音中的狀態顯示（HUDView 決定）
        audio.onInputNote = { [weak self] note in self?.hud.updateInputNote(note) }

        hud.onUndoTap = { [weak self] in
            Task { @MainActor in self?.controller.undoRequested() }
        }

        hotkeyMonitor = HotkeyMonitor(
            bindings: { [settings] in (settings.holdHotkey, settings.toggleHotkey) },
            isCapturing: { [weak self] in
                guard let self else { return false }
                // isEngaged 涵蓋排空窗（finishing）：該窗內的手動打字也必須觸發凍結。
                // CLI 聽寫進行中同樣算擷取中：Esc 要被吞掉並取消它（與熱鍵聽寫中按 Esc 一致）。
                return self.controller.isEngaged || self.cliDictation.isActive
            }
        )
        // 落在自家 HUD 上的滑鼠點擊交給 HUD 復原按鈕，不算使用者活動（規格 §3.3 HUD 常駐復原）
        hotkeyMonitor.isEventOnOwnHUD = { [weak self] point in
            self?.hud.containsScreenPoint(point) ?? false
        }
        // CLI 聽寫進行中：開始錄音的熱鍵動作（按住的按下、點按的觸發）＝結束錄音並定稿（ADR 0005），
        // 不開始熱鍵聽寫——麥克風與辨識引擎正被 CLI 那一段使用。之後的放開／取消到 controller 時它是 idle，自然 no-op。
        hotkeyMonitor.onHoldBegan = { [weak self] t in
            Task { @MainActor in
                guard let self else { return }
                if self.cliDictation.isActive {
                    self.cliDictation.hotkeyPressed()
                } else {
                    self.startHotkeyCapture { self.controller.holdBegan(at: t) }
                }
                self.refreshStatus()
            }
        }
        hotkeyMonitor.onHoldEnded = { [weak self] t in
            Task { @MainActor in
                self?.controller.holdEnded(at: t)
                self?.refreshStatus()
            }
        }
        hotkeyMonitor.onHoldCancelled = { [weak self] t in
            Task { @MainActor in
                self?.controller.holdCancelled(at: t)
                self?.refreshStatus()
            }
        }
        hotkeyMonitor.onToggle = { [weak self] t in
            Task { @MainActor in
                guard let self else { return }
                if self.cliDictation.isActive {
                    self.cliDictation.hotkeyPressed()
                } else {
                    self.startHotkeyCapture { self.controller.togglePressed(at: t) }
                }
                self.refreshStatus()
            }
        }
        hotkeyMonitor.onEscape = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // CLI 聽寫進行中：Esc＝丟棄這一段（等待中的 dictate 以 exit 5 結束），同熱鍵聽寫中按 Esc 取消
                if self.cliDictation.isActive {
                    self.cliDictation.cancel(source: "Esc")
                } else {
                    self.controller.escapePressed()
                }
                self.refreshStatus()
            }
        }
        hotkeyMonitor.onUserActivity = { [weak self] t in
            Task { @MainActor in
                self?.controller.userActivityDetected(at: t)
                self?.refreshStatus()
            }
        }
        // 切換前景 App＝使用者活動（規格 §3.4 凍結觸發器）
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            Task { @MainActor in
                self?.controller.userActivityDetected(at: Date().timeIntervalSinceReferenceDate)
                // 切前景 App 會改變 per-app 的核心模式解析結果，選單勾勾必須跟著重算——
                // token 只被三個改模式的 delegate 方法 bump，這條事件也要 bump，否則
                // 切 App 後選單勾勾會 stale（不反映新前景 App 的綁定）。
                self?.coreModeMenuToken += 1
            }
        }
        do {
            try hotkeyMonitor.start()
        } catch {
            statusLine = "熱鍵啟動失敗：請到「系統設定 › 隱私權與安全性 › 輔助使用」授權後重啟"
        }

        // 0.25s tick：驅動斷句與逾時
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                await MainActor.run {
                    self?.controller.tick(at: Date().timeIntervalSinceReferenceDate)
                    self?.cliDictation.tick()        // 音訊樣本停了也要能判 --max-seconds 與辨識逾時
                    self?.refreshStatus()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 先收掉遠端的 ssh 與橋接（遠端請求跟著斷），再停 CLI 聽寫（關麥克風），最後關 socket：
        // 等待中的 dictate 收到「已取消」、events 串流收到 EOF（exit 3）
        remoteManager.shutdown()
        cliDictation?.cancel(source: "app 結束")
        controlServer?.stop()
    }

    /// 本機控制介面：CLI 聽寫控制器＋請求處理器＋unix socket server。
    /// server 起不來（例如另一個 Saymend 已在使用同一個 socket）只記 log，熱鍵聽寫照常。
    private func startControlInterface(asr: ASREngineRouter, hud: any HUDPresenting,
                                       intentService: IntentService, traditionalize: TraditionalizeGuard?) {
        let cli = CLIDictationController(
            audio: audio,
            asr: asr,
            hud: hud,
            settings: settings,
            history: historyStore,
            // 每次聽寫現取：設定與詞彙表即時生效。CLI 沒有目標 App，簡繁只看全域輸出語系。
            postProcess: { [settings, vocabStore] in
                let convert: ((String) -> String)? = settings.outputLanguage == .zhTW
                    ? traditionalize.map { guardian in { guardian.apply($0, language: .zhTW) } }
                    : nil
                return TranscriptPostProcessor(vocab: vocabStore.all(), traditionalize: convert).apply
            },
            // `--polish`：走設定中的 provider（與熱鍵聽寫同一個 IntentService）。CLI 沒有可修正的目標，
            // 目標文字留空＝只會是新內容；失敗降級回本機後處理過的原文。
            polish: { [intentService] raw in
                await intentService.process(utteranceRaw: raw, context: IntentContext())
            },
            microphoneAccess: {
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized:
                    return .granted
                case .notDetermined:
                    AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    return .undetermined
                default:
                    return .denied
                }
            },
            hotkeyGate: { [weak self] in self?.controller.yieldForExternalCapture() ?? false },
            // 錄音結束後等辨識結果的上限：涵蓋 Whisper 遠端的上傳時限與本機模型的等待上限
            drainTimeout: { [settings] in 180 + settings.whisperModelWaitTimeout })
        cliDictation = cli

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let service = ControlService(
            cli: cli,
            hotkeyActivity: { [weak self] in self?.controller.activity ?? .idle },
            modelReady: { [settings, whisperLocalEngine] in
                // 只有本機 WhisperKit 有「模型還沒載入」這回事；系統內建與遠端引擎一律就緒
                guard settings.asrEngineKind == .whisperLocal else { return true }
                return await whisperLocalEngine.state() == .loaded
            },
            appVersion: appVersion,
            speech: speechService)
        controlService = service
        controller.onActivityChange = { [weak service] in service?.activityChanged() }
        cli.onPhaseChange = { [weak self, weak service] in
            service?.activityChanged()
            self?.refreshStatus()
        }

        let server = ControlServer(socketPath: ControlProtocol.resolvedSocketPath(), handler: service)
        do {
            try server.start()
            controlServer = server
            // 遠端橋接：請求經 app 內的控制連線進來，連線標著主機名稱（HUD／歷史據此標出來源）
            remoteManager.attach(
                connectControl: { [server] origin in try server.connectInProcess(origin: origin) },
                cancelDictation: { [weak cli] origin in
                    guard let cli, cli.activeOrigin == origin else { return }
                    cli.cancel(source: "遠端 \(origin) 已中斷")
                },
                speech: speechService)
        } catch {
            Self.controlLog.error("控制介面啟動失敗：\(String(describing: error), privacy: .public)")
        }
        // 控制介面沒起來時照樣嘗試：連不上的主機會在設定頁顯示原因
        remoteManager.startAutoConnect()
    }

    /// 朗讀的雲端 provider 失敗、改用系統語音時：沒有聽寫在進行才提示（不蓋掉聽寫中的 HUD），否則只留紀錄。
    private func presentSpeechFallback(_ reason: String) {
        guard controller?.activity == .idle, cliDictation?.phase ?? .idle == .idle else { return }
        guard speechFallbackGate.shouldNotify(reason) else { return }
        arbitratedHUD?.present(.notice("朗讀改用系統語音：\(reason)"))
    }

    /// 熱鍵要開始錄音前的麥克風權限閘門（輸入裝置 spec §5.8）：現行熱鍵路徑沒有權限檢查，首次授權是靠 AVAudioEngine 開麥時
    /// 系統自己跳提示；改用 AVCaptureSession 後不再依賴它。沒授權就不轉給 controller——
    /// 之後的放開／取消到 controller 時它沒在錄，自然 no-op（同 CLI 那段）。
    /// 按住熱鍵的按下與點按熱鍵的觸發都走這裡；點按在錄音中觸發（結束）時權限必然已授予，閘門直接放行。
    private func startHotkeyCapture(_ start: () -> Void) {
        switch MicrophonePermissionGate.decide(AudioCaptureDevices.authorization()) {
        case .proceed:
            start()
        case .requestAccessAndNotify(let notice):
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            arbitratedHUD?.present(.notice(notice))
        case .notify(let notice):
            arbitratedHUD?.present(.notice(notice))
        }
    }

    private func refreshStatus() {
        // 文字與 HUD 共用（StatusText）：同一個狀態只有一種說法
        let next = MenuStatusText.make(.init(
            cliPhase: cliDictation?.phase ?? .idle,
            cliOrigin: cliDictation?.activeOrigin,       // 遠端主機經橋接發起的標出主機名稱（docs/remote.md）
            hotkeyActivity: controller.activity,         // 與契約的 state 同一個來源
            hotkeyPhase: controller.phase,
            isLingering: controller.isLingering,
            isTargetingSelection: controller.isTargetingSelection))
        // 只在真的變動時才寫回：statusLine 是 @Published，每次賦值（即使值相同）都會觸發
        // objectWillChange。0.25s tick 每輪都呼叫本函式，若無條件賦值，閒置時每 250ms 就
        // 讓觀察 delegate 的 MenuBarExtra 內容重建一次，開著的子選單會被立刻關掉（閃退）。
        guard statusLine != next else { return }
        statusLine = next
    }

    /// 除錯用：2 秒內切到任一文字欄位，驗證鍵入路徑
    func debugInsert() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            try? keystroke.insert("Saymend 鍵入測試 OK。")
        }
    }

    /// 選單列點選第一區＝設本次聽寫的 session 覆蓋（規格 §3.2）。
    @MainActor
    func selectSessionCoreMode(_ modeID: String?) {
        settings.sessionCoreModeID = modeID
        coreModeMenuToken += 1
    }

    /// 選單列「設為全域預設」（規格 §3.2）。nil ＝ 回內建預設。
    @MainActor
    func selectDefaultCoreMode(_ modeID: String?) {
        settings.defaultCoreModeID = modeID
        coreModeMenuToken += 1
    }

    /// 選單列「將目前 App 綁定為此模式」（規格 §4.3）：寫入 AppProfile.coreModeID。
    /// 無 frontmost bundle ID 時不動作（選單項於該情境停用）。
    @MainActor
    func bindFrontAppToMode(_ modeID: String?) {
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return }
        var p = profileStore.profile(for: bundleID)
        p.coreModeID = modeID          // nil ＝「跟隨全域」解除綁定
        profileStore.update(p)
        coreModeMenuToken += 1
    }

    /// 選單列顯示用：目前實際生效的模式（走完整解析鏈，非只讀 raw setting）。
    @MainActor
    func currentActiveMode() -> CoreMode {
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let profile = bundle.map { profileStore.profile(for: $0) }
        return coreModeResolver.resolve(
            sessionModeID: settings.sessionCoreModeID,
            appModeID: profile?.coreModeID,
            defaultModeID: settings.defaultCoreModeID,
            availableModes: PromptAssembler.builtinCoreModes + coreModeStore.allUserModes())
    }

    /// 選單列與設定分頁共用的可選模式清單。
    @MainActor
    func allSelectableModes() -> [CoreMode] {
        PromptAssembler.builtinCoreModes + coreModeStore.allUserModes()
    }
}
