import Foundation
import Testing
import SaymendCore
@testable import SaymendApp

/// 設定頁「一般 › 聽寫」的輸入裝置（輸入裝置 spec §6.1）。
/// `ViewTreeInspection` 只走已求值的樹、看不進子 view 的 body 與 `ForEach` 的內容，所以分兩段驗：
/// 「一般」分頁有接上那一列，那一列自己的 body 有標題與系統預設選項。提示文字與「再試一次」由
/// `AudioInputMenuModelTests`（Core）與 `AudioDeviceCatalogTests` 涵蓋，實際點按留給實機驗收。
@MainActor
@Suite struct InputDeviceSettingsUITests {
    let jack = AudioInputDevice(uid: "BuiltInHeadphoneInputDevice", name: "外接麥克風", kind: .builtIn)

    func make() -> (AppSettings, AudioDeviceCatalog) {
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults, secrets: InMemorySecretStore())
        let devices = [jack]
        let catalog = AudioDeviceCatalog(settings: settings, discover: { devices }, systemDefault: { devices.first },
                                         observeHardware: false)
        return (settings, catalog)
    }

    @Test func theGeneralTabShowsTheInputDeviceRowOnlyWhenACatalogIsGiven() {
        let (settings, catalog) = make()
        #expect(ViewTreeInspection.containsUnhiddenType(
            named: "SaymendApp.InputDevicePickerRow",
            in: GeneralSettingsTab(settings: settings, audioCatalog: catalog).body))
        #expect(!ViewTreeInspection.containsUnhiddenType(
            named: "SaymendApp.InputDevicePickerRow",
            in: GeneralSettingsTab(settings: settings).body))
    }

    @Test func theRowShowsItsLabelAndTheSystemDefaultOption() {
        let (_, catalog) = make()
        let texts = ViewTreeInspection.unhiddenTextStrings(in: InputDevicePickerRow(catalog: catalog).body)
        #expect(texts.contains("輸入裝置"))
        #expect(texts.contains("系統預設（目前：外接麥克風）"))
    }

    @Test func theSettingsShellPassesTheCatalogToTheGeneralTab() {
        let (settings, catalog) = make()
        let shell = SettingsView(settings: settings, audioCatalog: catalog)
        #expect(shell.audioCatalog === catalog)
    }
}
