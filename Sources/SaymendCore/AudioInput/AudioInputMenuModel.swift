import Foundation

/// 選單列「輸入裝置」子選單與設定頁「輸入裝置」下拉選單共用的模型（輸入裝置 spec §6.1、§6.2）。
/// 誰打勾、怎麼分組排序、不在的裝置怎麼顯示、要不要提示，全部在這裡決定；view 只負責畫（比照 `CoreModeMenuModel`）。
public struct AudioInputMenuModel: Equatable, Sendable {
    public static let systemDefaultRowID = "__systemDefault__"

    public struct Row: Equatable, Identifiable, Sendable {
        /// 裝置 UID；系統預設那列是 `AudioInputMenuModel.systemDefaultRowID`
        public let id: String
        /// 設定頁用的文字（不帶勾勾）
        public let title: String
        /// 選單列用的文字：打勾的列加 "✓ "，其他加三個空白對齊（沿用 `CoreModeMenu` 的寫法）
        public let menuTitle: String
        public let isChecked: Bool
        /// 點這一列時要選的值
        public let selection: AudioInputSelection
    }

    public enum HintTone: Equatable, Sendable {
        /// 橘色：選的裝置這次不會被用到，或上次出了問題
        case warning
        /// 灰色：說明性質
        case info
    }

    public struct Hint: Equatable, Identifiable, Sendable {
        public let id: String
        public let text: String
        public let tone: HintTone
        /// 非 nil＝這條提示旁要放「再試一次」按鈕，按下時選這個值（spec §6.1）
        public let retrySelection: AudioInputSelection?
    }

    /// 「系統預設（目前：○○）」
    public let systemDefaultRow: Row
    /// 實體裝置（聚合裝置也歸這組：使用者自建的聚合裝置多半是實體麥克風的組合）
    public let physicalRows: [Row]
    /// 虛擬裝置（只限 transport type 為 virtual）
    public let virtualRows: [Row]
    /// 選了、但目前不在清單裡的裝置：仍列出並打勾，不會因為拔掉就把使用者的選擇洗掉
    public let missingRow: Row?
    public let hints: [Hint]

    public init(devices: [AudioInputDevice], systemDefault: AudioInputDevice?,
                selection: AudioInputSelection, marks: AudioInputMarks) {
        let selectedUID = selection.uid

        let defaultTitle = "系統預設（目前：\(systemDefault?.name ?? "沒有輸入裝置")）"
        let defaultChecked = selection == .systemDefault
        systemDefaultRow = Row(id: Self.systemDefaultRowID, title: defaultTitle,
                               menuTitle: Self.menuTitle(defaultTitle, checked: defaultChecked),
                               isChecked: defaultChecked, selection: .systemDefault)

        // 名稱相同時再比 UID，順序才穩定（同名的兩個裝置都要列出、各自打勾）
        let sorted = devices.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.uid < b.uid : order == .orderedAscending
        }
        func row(_ device: AudioInputDevice) -> Row {
            let checked = device.uid == selectedUID
            return Row(id: device.uid, title: device.name,
                       menuTitle: Self.menuTitle(device.name, checked: checked),
                       isChecked: checked, selection: .device(uid: device.uid, lastKnownName: device.name))
        }
        physicalRows = sorted.filter { $0.kind != .virtual }.map(row)
        virtualRows = sorted.filter { $0.kind == .virtual }.map(row)

        let selectedDevice = selectedUID.flatMap { uid in devices.first { $0.uid == uid } }
        if case .device(let uid, let name) = selection, selectedDevice == nil {
            missingRow = Row(id: uid, title: "\(name)（未連接）",
                             menuTitle: Self.menuTitle("\(name)（未連接，改用系統預設）", checked: true),
                             isChecked: true, selection: selection)
        } else {
            missingRow = nil
        }

        hints = Self.hints(selection: selection, selectedDevice: selectedDevice,
                           systemDefault: systemDefault, marks: marks)
    }

    private static func menuTitle(_ text: String, checked: Bool) -> String {
        (checked ? "✓ " : "   ") + text
    }

    /// 提示的順序固定：找不到 → 沒有聲音資料 → 上次無法開啟 → 藍牙 → 虛擬。選系統預設時一條都沒有。
    private static func hints(selection: AudioInputSelection, selectedDevice: AudioInputDevice?,
                              systemDefault: AudioInputDevice?, marks: AudioInputMarks) -> [Hint] {
        guard case .device(let uid, let lastKnownName) = selection else { return [] }
        guard let device = selectedDevice else {
            return [Hint(id: "missing", text: "找不到 \(lastKnownName)，聽寫時會改用系統預設。",
                         tone: .warning, retrySelection: nil)]
        }
        // 選的裝置剛好就是系統預設時，開麥流程沒有東西可退（spec §5.6 第 2、5 步），
        // 提示不能說「會改用系統預設」。
        let isSystemDefault = systemDefault?.uid == uid
        var result: [Hint] = []
        if marks.noData.contains(uid) {
            let text = isSystemDefault
                ? "\(device.name) 上次沒有送出聲音資料。"
                : "\(device.name) 上次沒有送出聲音資料，聽寫時會改用系統預設。"
            result.append(Hint(id: "noData", text: text, tone: .warning,
                               retrySelection: .device(uid: uid, lastKnownName: device.name)))
        }
        if marks.lastOpenFailed == uid {
            let text = isSystemDefault
                ? "上次聽寫無法開啟 \(device.name)。"
                : "上次聽寫無法開啟 \(device.name)，改用了系統預設。"
            result.append(Hint(id: "openFailed", text: text, tone: .warning, retrySelection: nil))
        }
        switch device.kind {
        case .bluetooth:
            result.append(Hint(id: "bluetooth", text: "藍牙耳機當麥克風時通常會切到通話模式，收音和播放的音質都會下降。",
                               tone: .info, retrySelection: nil))
        case .virtual:
            result.append(Hint(id: "virtual", text: "虛擬裝置收的是其他 App 送進來的聲音，不是你的麥克風。",
                               tone: .info, retrySelection: nil))
        case .builtIn, .usb, .continuity, .aggregate, .other:
            break
        }
        return result
    }
}
