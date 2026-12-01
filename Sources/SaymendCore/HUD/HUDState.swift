public enum ListeningMode: Equatable, Sendable {
    case hold
    case locked
}

/// HUD 顯示狀態（規格 §3.1／§3.3／§3.4 的 M2 子集）
public enum HUDState: Equatable, Sendable {
    case hidden
    case listening(mode: ListeningMode, volatile: String)
    /// 選取即目標模式聽寫中（規格 §3.6）：緩衝不上屏，volatile 只進 HUD
    case selectionListening(mode: ListeningMode, volatile: String)
    /// 8 秒延續窗：可口頭修正／復原（規格 §3.4）
    case lingering
    /// M8：批次 ASR 引擎等待辨識結果中（spec §5.2）
    case transcribing
    /// M9：本機引擎載入模型中（首次含 ANE 編譯，可能數分鐘）
    case loadingModel
    /// issue #18：聽寫中但整段都沒偵測到語音（麥克風可能太遠）。
    /// 與 `.listening` 並列而非取代其語意——聽寫階段仍在進行，那個事實不能從畫面上消失。
    case noSpeechDetected(mode: ListeningMode)
    /// `saymend dictate` 發起的聽寫正在錄音（CLI 來源）。錄音一定要看得見：介面能從別的行程開麥克風，
    /// 不能靜默開麥。結果不上屏，所以沒有復原鈕；`loadingModel`＝本機模型還在載入（錄音照常進行）。
    /// `origin`：遠端橋接發起時是主機名稱（docs/remote.md），本機 CLI 是 nil——兩者在畫面上要分得出來。
    case cliListening(volatile: String, loadingModel: Bool, origin: String? = nil)
    case notice(String)
    /// 最近異動的 inline diff（規格 §3.5 降級）：overlay 不可用時在 HUD 呈現
    case diff([DiffWindow])
}

public extension HUDState {
    /// 收音中的四種狀態。輸入裝置的備援字樣只在這些狀態顯示（輸入裝置 spec §6.3）。
    /// 刻意不用 `default`：日後新增 HUD 狀態時，編譯器會逼人決定它算不算收音中。
    var isRecording: Bool {
        switch self {
        case .listening, .selectionListening, .cliListening, .noSpeechDetected:
            return true
        case .hidden, .lingering, .transcribing, .loadingModel, .notice, .diff:
            return false
        }
    }
}

public protocol HUDPresenting: AnyObject {
    func present(_ state: HUDState)
    /// issue #61：內容沒上屏、唯一副本在剪貼簿的提示（救援提示）。包在外面的 `HUDArbiter` 保證它至少停留
    /// `HUDArbiter.minimumHold`，期間到達的狀態延後重播。
    /// **必須是 requirement**（不能只寫在 extension）：controller 經 `any HUDPresenting` 呼叫，
    /// 只寫在 extension 會靜態派發到預設實作，arbiter 的覆寫永遠不會被叫到。
    func presentRescueNotice(_ message: String)
}

public extension HUDPresenting {
    /// 沒有仲裁能力的實作（`HUDWindowController`、未包 arbiter 的路徑）＝一般 notice，與 #61 之前逐位元相同。
    func presentRescueNotice(_ message: String) { present(.notice(message)) }
}
