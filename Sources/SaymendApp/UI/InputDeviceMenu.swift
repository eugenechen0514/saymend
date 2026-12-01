import SwiftUI
import SaymendCore

/// 選單列「輸入裝置」子選單（輸入裝置 spec §6.2）。這是**長期設定**，不是「本次聽寫」的覆蓋，
/// 所以標題不加「（本次聽寫）」。重選同一個裝置也會呼叫 catalog（解除「沒有聲音資料」標記）。
/// 只在 catalog 真的有變動時才重建（catalog 不會無謂 publish），不跟 0.25 秒的 tick 重建。
struct InputDeviceMenu: View {
    @ObservedObject var catalog: AudioDeviceCatalog

    var body: some View {
        let model = catalog.menuModel
        Menu("輸入裝置") {
            Button(model.systemDefaultRow.menuTitle) { catalog.select(model.systemDefaultRow.selection) }
            if let missing = model.missingRow {
                Button(missing.menuTitle) { catalog.select(missing.selection) }
            }
            Divider()
            ForEach(model.physicalRows) { row in
                Button(row.menuTitle) { catalog.select(row.selection) }
            }
            if !model.virtualRows.isEmpty {
                Section("虛擬裝置") {
                    ForEach(model.virtualRows) { row in
                        Button(row.menuTitle) { catalog.select(row.selection) }
                    }
                }
            }
        }
    }
}
