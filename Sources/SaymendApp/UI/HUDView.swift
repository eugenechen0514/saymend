import SwiftUI
import SaymendCore

/// HUD 顯示資料
final class HUDModel: ObservableObject {
    @Published var state: HUDState = .hidden
    @Published var level: Float = 0
    /// 輸入裝置的備援字樣（輸入裝置 spec §6.3）。比照 `level`：由收音元件直接更新，不經 `HUDState` 與 HUD 仲裁
    @Published var inputNote: String?
    var onUndoTap: (() -> Void)?
    /// 內容實際渲染尺寸回報：視窗尺寸由 controller 手動貼齊，不得走 autolayout
    /// （macOS 26 的 NSHostingView 視窗尺寸約束會在 layout pass 內重入 update-constraints 而被 AppKit 摔例外）
    var onContentSizeChange: ((CGSize) -> Void)?
}

/// 螢幕下緣浮條（規格 §3.1）：模式、音量、volatile 預覽、通知
struct HUDView: View {
    @ObservedObject var model: HUDModel

    /// 要顯示在第二行的輸入裝置字樣：只在收音中的四種狀態顯示（spec §6.3），其他狀態（延續窗、notice、diff…）一律不顯示
    static func inputNoteLine(state: HUDState, note: String?) -> String? {
        guard state.isRecording, let note, !note.isEmpty else { return nil }
        return note
    }

    var body: some View {
        let noteLine = Self.inputNoteLine(state: model.state, note: model.inputNote)
        // padding、背景、fixedSize、onGeometryChange 都掛在外層 VStack：留在 HStack 上的話，量到的尺寸只有第一行，
        // 視窗被貼齊後第二行會被裁掉
        VStack(alignment: .leading, spacing: 2) {
            // 這一行自己也要 fixedSize：只掛在外層時，VStack 回頭分給它的寬度會比理想值少一點點（小數誤差），
            // 「復原」等文字就折成兩行、把整行擠出視窗
            mainRow.fixedSize()
            if let noteLine {
                Text(noteLine)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // 一行維持膠囊（與改動前相同）；兩行的膠囊很怪，改圓角矩形
        .background(.ultraThinMaterial,
                    in: noteLine == nil ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
        // fixedSize：量測永遠取理想尺寸，不受視窗當下大小壓縮——否則「先縮小再變大」的內容
        // 會被舊視窗尺寸截斷、回報值卡死在壓縮後的大小，視窗永遠長不回來
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            model.onContentSizeChange?(size)
        }
    }

    /// 原本的一行內容（模式、音量、暫時文字、通知…）
    @ViewBuilder private var mainRow: some View {
        HStack(spacing: 10) {
            switch model.state {
            case .hidden:
                EmptyView()
            case .listening(let mode, let volatile):
                Image(systemName: "mic.fill")
                    .foregroundStyle(.red)
                LevelBar(level: model.level)
                Text(StatusText.listening(locked: mode == .locked))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !volatile.isEmpty {
                    Text(volatile)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: 360, alignment: .leading)
                }
                UndoPill(action: model.onUndoTap)
            // issue #18：麥克風圖示改成橘色的警示版本，文字直接說「太遠」而非只報告
            // 「沒偵測到語音」——使用者要的是下一步動作。「聽寫階段仍在進行」這個事實
            // 由圖示與「聽寫中」字樣承載，不會從畫面上消失。
            //
            // **音量條刻意拿掉。** 它畫的是絕對音量，而 VAD 判的是相對能量——兩者是不同的量。
            // 絕對音量條一邊跳、旁邊一邊寫「沒偵測到語音」，正是 #18 點名「等於在說謊」的畫面。
            // 代價：使用者少了「麥克風全死」與「麥克風太遠」的區分線索。若實機回報需要，
            // 該補的是一個以相對能量為準的指示，而不是把絕對音量條放回來。
            case .noSpeechDetected(let mode):
                Image(systemName: "mic.slash.fill")
                    .foregroundStyle(.orange)
                Text(StatusText.listening(locked: mode == .locked))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("沒偵測到語音——麥克風可能太遠")
                    .font(.caption)
                    .foregroundStyle(.orange)
                UndoPill(action: model.onUndoTap)
            case .selectionListening(_, let volatile):
                Image(systemName: "character.cursor.ibeam")
                    .foregroundStyle(.orange)
                LevelBar(level: model.level)
                Text(StatusText.selectionListening)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !volatile.isEmpty {
                    Text(volatile)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: 360, alignment: .leading)
                }
            // CLI 來源（`saymend dictate`）：與熱鍵聽寫同樣的紅色麥克風＋音量條，標明是 CLI、Esc 可取消。
            // 遠端橋接發起的（origin＝主機名稱）另外標出主機，和本機 CLI 分得開。
            case .cliListening(let volatile, let loadingModel, let origin):
                Image(systemName: "mic.fill")      // 錄音一律是紅色麥克風；來源寫在文字裡
                    .foregroundStyle(.red)
                LevelBar(level: model.level)
                Text(StatusText.cliListening(loadingModel: loadingModel, origin: origin))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !volatile.isEmpty {
                    Text(volatile)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: 360, alignment: .leading)
                }
            case .lingering:
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                Text(StatusText.lingering)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                UndoPill(action: model.onUndoTap)
            case .transcribing:
                Image(systemName: "hourglass")
                    .foregroundStyle(.secondary)
                Text(StatusText.transcribing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            // issue #17：加上已等待秒數。載入期間 App 的 CPU 幾乎是 0%，一行不動的字
            // 與當機在畫面上沒有差別——實機回報使用者就是這樣放棄的。
            case .loadingModel:
                Image(systemName: "hourglass")
                    .foregroundStyle(.secondary)
                LoadingModelElapsedText()
            case .notice(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                Text(message).font(.caption)
            case .diff(let windows):
                Image(systemName: "text.magnifyingglass")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(windows.prefix(3).enumerated()), id: \.offset) { _, window in
                        Text(Self.attributed(window))
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if windows.count > 3 {
                        Text("…共 \(windows.count) 處異動")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// diff 窗口 → 富文字：刪除＝刪除線＋紅、 新增＝底線（規格 §3.5）
    static func attributed(_ window: DiffWindow) -> AttributedString {
        var out = AttributedString()
        for op in window.ops {
            switch op {
            case .kept(let t):
                var seg = AttributedString(t)
                seg.foregroundColor = .secondary
                out += seg
            case .deleted(let t):
                var seg = AttributedString(t)
                seg.strikethroughStyle = .single
                seg.foregroundColor = .red
                out += seg
            case .added(let t):
                var seg = AttributedString(t)
                seg.underlineStyle = .single
                out += seg
            }
        }
        return out
    }
}

/// 復原鈕：規格 §3.3「HUD 常駐復原」。onTapGesture 在 nonactivating panel 上可點且不搶焦點。
struct UndoPill: View {
    var action: (() -> Void)?
    var body: some View {
        Text("復原")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
            .onTapGesture { action?() }
    }
}

/// 簡易音量條
struct LevelBar: View {
    var level: Float
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(.green)
                    .frame(width: geo.size.width * CGFloat(min(max(level, 0), 1)))
            }
        }
        .frame(width: 60, height: 6)
    }
}

/// HUD 的「載入模型中… m:ss」（issue #17）。
///
/// 秒數從**這個 HUD 狀態出現**時起算，不是模型載入實際開始的時刻——使用者關心的是
/// 「我按下熱鍵之後等了多久」，而不是背景那趟載入跑了多久（那個數字在設定頁）。
/// 這也讓 `HUDState.loadingModel` 不必帶 payload，Core 零改動。
///
/// 用 `TimelineView` 而不是自己開 Timer：HUD 隱藏時 SwiftUI 會自動停掉排程，
/// 不必手動管生命週期。
private struct LoadingModelElapsedText: View {
    @State private var appearedAt = Date()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text("載入模型中… \(ModelLoadStatusText.elapsed(context.date.timeIntervalSince(appearedAt)))"
                 + "（首次較久）")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .onAppear { appearedAt = Date() }
    }
}
