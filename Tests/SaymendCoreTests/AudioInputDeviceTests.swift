import Foundation
import Testing
@testable import SaymendCore

private func freshSettings() -> (AppSettings, UserDefaults) {
    let suite = "test-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    d.removePersistentDomain(forName: suite)
    return (AppSettings(defaults: d, secrets: InMemorySecretStore()), d)
}

// MARK: - transport type → 種類

/// 數值以字面值釘住（不是常數名）：前三個是 2026-12-01 實驗時從真實裝置讀到的，
/// 其餘是本機 SDK 的常數值。常數若在 SDK 裡改名，這裡仍能抓到對照關係被改壞。
@Test(arguments: [
    (UInt32(1651274862), AudioInputKind.builtIn),       // 'bltn'：外接麥克風（耳機孔）、MacBook 內建
    (UInt32(1986622068), AudioInputKind.virtual),       // 'virt'：BlackHole 等
    (UInt32(1667463012), AudioInputKind.continuity),    // 'ccwd'：iPhone 麥克風（有線接續互通）
    (UInt32(1667463020), AudioInputKind.continuity),    // 'ccwl'：iPhone 麥克風（無線接續互通）
    (UInt32(1970496032), AudioInputKind.usb),           // 'usb '
    (UInt32(1651275109), AudioInputKind.bluetooth),     // 'blue'
    (UInt32(1651271009), AudioInputKind.bluetooth),     // 'blea'
    (UInt32(1735554416), AudioInputKind.aggregate),     // 'grup'
    (UInt32(1718055536), AudioInputKind.aggregate),     // 'fgrp'
    (UInt32(0), AudioInputKind.other),
    (UInt32(0x68646D69), AudioInputKind.other),         // 'hdmi'：沒有特別處理的種類
])
func transportTypeMapsToKind(transportType: UInt32, expected: AudioInputKind) {
    #expect(AudioInputKind(transportType: transportType) == expected)
}

// MARK: - 選擇

@Test func selectionUIDIsOnlyPresentForASpecificDevice() {
    #expect(AudioInputSelection.systemDefault.uid == nil)
    #expect(AudioInputSelection.device(uid: "U1", lastKnownName: "麥克風").uid == "U1")
}

// MARK: - 設定的保存

@Test func audioInputSelectionDefaultsToSystemDefault() {
    let (s, _) = freshSettings()
    #expect(s.audioInputSelection == .systemDefault)
}

@Test func audioInputSelectionRoundTripsASpecificDevice() {
    let (s, _) = freshSettings()
    s.audioInputSelection = .device(uid: "BlackHole2ch_UID", lastKnownName: "BlackHole 2ch")
    #expect(s.audioInputSelection == .device(uid: "BlackHole2ch_UID", lastKnownName: "BlackHole 2ch"))
}

@Test func choosingSystemDefaultRemovesBothKeys() {
    let (s, d) = freshSettings()
    s.audioInputSelection = .device(uid: "U1", lastKnownName: "麥克風")
    s.audioInputSelection = .systemDefault
    #expect(d.object(forKey: "audioInputDeviceUID") == nil)
    #expect(d.object(forKey: "audioInputDeviceName") == nil)
    #expect(s.audioInputSelection == .systemDefault)
}

/// key 名以字面值釘住：改了 key，使用者已選的裝置就等同被清空。
@Test func audioInputKeysArePinnedByLiteralName() {
    let (s, d) = freshSettings()
    d.set("U9", forKey: "audioInputDeviceUID")
    d.set("某支麥克風", forKey: "audioInputDeviceName")
    #expect(s.audioInputSelection == .device(uid: "U9", lastKnownName: "某支麥克風"))

    s.audioInputSelection = .device(uid: "U2", lastKnownName: "另一支")
    #expect(d.string(forKey: "audioInputDeviceUID") == "U2")
    #expect(d.string(forKey: "audioInputDeviceName") == "另一支")
}

@Test func emptyStoredUIDMeansSystemDefault() {
    let (s, d) = freshSettings()
    d.set("", forKey: "audioInputDeviceUID")
    d.set("殘留的名稱", forKey: "audioInputDeviceName")
    #expect(s.audioInputSelection == .systemDefault)
}

@Test func missingStoredNameFallsBackToUID() {
    let (s, d) = freshSettings()
    d.set("U3", forKey: "audioInputDeviceUID")
    #expect(s.audioInputSelection == .device(uid: "U3", lastKnownName: "U3"))
}
