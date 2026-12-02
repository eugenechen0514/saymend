import Combine
import Foundation
import Testing
import SaymendCore
@testable import SaymendApp

/// 輸入裝置清單的行為（不碰硬體：列舉與系統預設都注入假的）。
@MainActor
@Suite struct AudioDeviceCatalogTests {
    let jack = AudioInputDevice(uid: "BuiltInHeadphoneInputDevice", name: "外接麥克風", kind: .builtIn)
    let builtIn = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro的麥克風", kind: .builtIn)

    final class FakeHardware {
        var devices: [AudioInputDevice]
        var systemDefault: AudioInputDevice?
        init(devices: [AudioInputDevice], systemDefault: AudioInputDevice?) {
            self.devices = devices
            self.systemDefault = systemDefault
        }
    }

    func make(_ hw: FakeHardware) -> (AudioDeviceCatalog, AppSettings) {
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults, secrets: InMemorySecretStore())
        let catalog = AudioDeviceCatalog(settings: settings, discover: { hw.devices },
                                         systemDefault: { hw.systemDefault }, observeHardware: false)
        return (catalog, settings)
    }

    @Test func itListsDevicesAndTheSystemDefaultWhenCreated() {
        let (catalog, _) = make(FakeHardware(devices: [jack, builtIn], systemDefault: jack))
        #expect(catalog.devices == [jack, builtIn])
        #expect(catalog.systemDefault == jack)
        #expect(catalog.selection == .systemDefault)
    }

    @Test func selectingADeviceWritesTheSettingWithItsCurrentName() {
        let (catalog, settings) = make(FakeHardware(devices: [jack, builtIn], systemDefault: jack))
        catalog.select(.device(uid: builtIn.uid, lastKnownName: "舊名稱"))
        let expected = AudioInputSelection.device(uid: builtIn.uid, lastKnownName: "MacBook Pro的麥克風")
        #expect(catalog.selection == expected)
        #expect(settings.audioInputSelection == expected)

        catalog.select(.systemDefault)
        #expect(settings.audioInputSelection == .systemDefault)
    }

    /// 「未連接」那列：清單裡找不到時沿用傳進來的名稱。
    @Test func selectingAMissingDeviceKeepsItsLastKnownName() {
        let (catalog, settings) = make(FakeHardware(devices: [jack], systemDefault: jack))
        catalog.select(.device(uid: "GONE", lastKnownName: "拔掉的麥克風"))
        #expect(settings.audioInputSelection == .device(uid: "GONE", lastKnownName: "拔掉的麥克風"))
    }

    /// 「再試一次」與選單列重選同一個裝置：選擇不變，但要解除它的標記（spec §6.1）。
    @Test func reselectingTheSameDeviceClearsItsMarks() {
        let (catalog, _) = make(FakeHardware(devices: [jack, builtIn], systemDefault: jack))
        catalog.select(.device(uid: builtIn.uid, lastKnownName: builtIn.name))
        catalog.markNoData(builtIn.uid)
        catalog.markOpenFailed(builtIn.uid)
        #expect(catalog.marks.noData == [builtIn.uid])

        catalog.select(.device(uid: builtIn.uid, lastKnownName: builtIn.name))
        #expect(catalog.marks == AudioInputMarks())
    }

    @Test func markHelpersUpdateTheMarks() {
        let (catalog, _) = make(FakeHardware(devices: [jack], systemDefault: jack))
        catalog.markNoData(jack.uid)
        catalog.markOpenFailed(jack.uid)
        catalog.openSucceeded(jack.uid)
        #expect(catalog.marks.lastOpenFailed == nil)
        #expect(catalog.marks.noData == [jack.uid])
        catalog.receivedData(from: jack.uid)
        #expect(catalog.marks.noData.isEmpty)
    }

    @Test func refreshPicksUpHardwareChanges() {
        let hw = FakeHardware(devices: [jack], systemDefault: jack)
        let (catalog, _) = make(hw)
        hw.devices = [jack, builtIn]
        hw.systemDefault = builtIn
        catalog.refresh()
        #expect(catalog.devices == [jack, builtIn])
        #expect(catalog.systemDefault == builtIn)
    }

    /// 選單列觀察 catalog：多餘的 publish 會讓開著的子選單被關掉（spec §6.2），所以沒變就不能 publish。
    @Test func nothingIsPublishedWhenNothingChanged() {
        let hw = FakeHardware(devices: [jack, builtIn], systemDefault: jack)
        let (catalog, _) = make(hw)
        catalog.select(.device(uid: builtIn.uid, lastKnownName: builtIn.name))
        var publishes = 0
        let token = catalog.objectWillChange.sink { publishes += 1 }
        catalog.refresh()                                                      // 硬體沒變
        catalog.select(.device(uid: builtIn.uid, lastKnownName: builtIn.name)) // 選擇沒變、也沒有標記
        catalog.openSucceeded(builtIn.uid)                                     // 沒有可清的標記
        catalog.receivedData(from: builtIn.uid)
        #expect(publishes == 0)
        token.cancel()
    }
}
