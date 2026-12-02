import SwiftUI
import SaymendCore

/// 設定頁「一般 › 聽寫」的輸入裝置選擇（輸入裝置 spec §6.1）。
/// 獨立成 struct：全部展開在 `GeneralSettingsTab` 的 Form 裡會讓 SwiftUI 型別檢查器超時（比照該檔其他段落）。
/// 誰打勾、怎麼分組、要不要提示，全部由 `AudioInputMenuModel` 決定。
struct InputDevicePickerRow: View {
    @ObservedObject var catalog: AudioDeviceCatalog

    /// Picker 的 tag 用字串（裝置 UID／系統預設的固定 id），不直接用 `AudioInputSelection`：
    /// 同一個裝置的 `lastKnownName` 不同時，tag 會對不上
    private static func tag(for selection: AudioInputSelection) -> String {
        selection.uid ?? AudioInputMenuModel.systemDefaultRowID
    }

    var body: some View {
        let model = catalog.menuModel
        let rowsByTag = Dictionary(
            ([model.systemDefaultRow] + (model.missingRow.map { [$0] } ?? []) + model.physicalRows + model.virtualRows)
                .map { (Self.tag(for: $0.selection), $0.selection) },
            uniquingKeysWith: { first, _ in first })

        Picker("輸入裝置", selection: Binding(
            get: { Self.tag(for: catalog.selection) },
            set: { tag in
                if let selection = rowsByTag[tag] { catalog.select(selection) }
            })) {
            Text(model.systemDefaultRow.title).tag(Self.tag(for: model.systemDefaultRow.selection))
            if let missing = model.missingRow {
                Text(missing.title).tag(Self.tag(for: missing.selection))
            }
            Section {
                ForEach(model.physicalRows) { row in
                    Text(row.title).tag(Self.tag(for: row.selection))
                }
            }
            if !model.virtualRows.isEmpty {
                Section("虛擬裝置") {
                    ForEach(model.virtualRows) { row in
                        Text(row.title).tag(Self.tag(for: row.selection))
                    }
                }
            }
        }
        .pickerStyle(.menu)   // 裝置可能很多，不適合 segmented 或 radioGroup

        ForEach(model.hints) { hint in
            HStack(spacing: 8) {
                Text(hint.text)
                    .font(.caption)
                    .foregroundStyle(hint.tone == .warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                // 「再試一次」不靠在 Picker 重選同一個值：選到同一個值時 SwiftUI 不一定會呼叫 setter（spec §6.1）
                if let retry = hint.retrySelection {
                    Button("再試一次") { catalog.select(retry) }
                        .controlSize(.small)
                }
            }
        }
    }
}
