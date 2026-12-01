import Testing
@testable import SaymendCore

private let jack = AudioInputDevice(uid: "BuiltInHeadphoneInputDevice", name: "外接麥克風", kind: .builtIn)
private let builtIn = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro的麥克風", kind: .builtIn)
private let blackHole = AudioInputDevice(uid: "BlackHole2ch_UID", name: "BlackHole 2ch", kind: .virtual)

/// 假的「查裝置／開啟」：記下每次被要求開啟的裝置，`failing` 裡的 UID 開不起來。
/// handle 用裝置 UID，方便斷言「開的是哪個」。
private final class FakeDevices {
    var connected: [AudioInputDevice]
    var systemDefault: AudioInputDevice?
    var failing: Set<String> = []
    private(set) var openCalls: [String] = []

    init(connected: [AudioInputDevice] = [jack, builtIn, blackHole], systemDefault: AudioInputDevice? = jack) {
        self.connected = connected
        self.systemDefault = systemDefault
    }

    func run(_ selection: AudioInputSelection,
             authorization: MicrophoneAuthorization = .authorized,
             marks: AudioInputMarks = AudioInputMarks()) throws -> AudioCaptureStartResult<String> {
        try AudioCaptureStartPlan.run(
            selection: selection, authorization: authorization, marks: marks,
            lookup: { uid in self.connected.first { $0.uid == uid } },
            systemDefault: { self.systemDefault },
            open: { device in
                self.openCalls.append(device.uid)
                return self.failing.contains(device.uid) ? nil : device.uid
            })
    }
}

private func select(_ d: AudioInputDevice) -> AudioInputSelection {
    .device(uid: d.uid, lastKnownName: d.name)
}

private func marked(noData uids: String...) -> AudioInputMarks {
    var m = AudioInputMarks()
    uids.forEach { m.markNoData($0) }
    return m
}

// MARK: - 權限

@Test(arguments: [MicrophoneAuthorization.notDetermined, .denied])
func unauthorizedThrowsWithoutTryingToOpenAnything(authorization: MicrophoneAuthorization) {
    let fake = FakeDevices()
    #expect(throws: AudioCaptureStartError.notAuthorized) {
        try fake.run(select(builtIn), authorization: authorization)
    }
    #expect(fake.openCalls.isEmpty, "權限不分裝置，不能走備援")
}

// MARK: - 選系統預設

@Test func systemDefaultOpensTheCurrentDefault() throws {
    let fake = FakeDevices(systemDefault: builtIn)
    let r = try fake.run(.systemDefault)
    #expect(r.handle == builtIn.uid)
    #expect(r.device == builtIn)
    #expect(r.note == nil)
    #expect(r.attempts == [AudioCaptureAttempt(device: builtIn, succeeded: true)])
}

@Test func systemDefaultWithNoInputDeviceThrows() {
    let fake = FakeDevices(connected: [], systemDefault: nil)
    #expect(throws: AudioCaptureStartError.noInputDevice) { try fake.run(.systemDefault) }
}

@Test func systemDefaultThatFailsToOpenThrows() {
    let fake = FakeDevices()
    fake.failing = [jack.uid]
    #expect(throws: AudioCaptureStartError.openFailed(name: "外接麥克風")) { try fake.run(.systemDefault) }
    #expect(fake.openCalls == [jack.uid])
}

@Test func systemDefaultMarkedNoDataStillOpensWithANote() throws {
    let fake = FakeDevices()
    let r = try fake.run(.systemDefault, marks: marked(noData: jack.uid))
    #expect(r.handle == jack.uid)
    #expect(r.note == .defaultHadNoData(name: "外接麥克風"))
}

// MARK: - 選指定裝置

@Test func aPresentDeviceIsOpenedDirectly() throws {
    let fake = FakeDevices()
    let r = try fake.run(select(blackHole))
    #expect(r.handle == blackHole.uid)
    #expect(r.note == nil)
    #expect(r.openFailedUID == nil)
    #expect(fake.openCalls == [blackHole.uid])
}

@Test func aMissingDeviceFallsBackWithItsLastKnownName() throws {
    let fake = FakeDevices()
    let r = try fake.run(.device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風"))
    #expect(r.handle == jack.uid)
    #expect(r.note == .fallback(.missing(name: "拔掉的麥克風")))
    #expect(r.openFailedUID == nil)
    #expect(fake.openCalls == [jack.uid])
}

@Test func aDeviceThatFailsToOpenFallsBackAndIsReported() throws {
    let fake = FakeDevices()
    fake.failing = [builtIn.uid]
    let r = try fake.run(select(builtIn))
    #expect(r.handle == jack.uid)
    #expect(r.note == .fallback(.openFailed(name: "MacBook Pro的麥克風")))
    #expect(r.openFailedUID == builtIn.uid)
    #expect(r.attempts == [AudioCaptureAttempt(device: builtIn, succeeded: false),
                           AudioCaptureAttempt(device: jack, succeeded: true)])
}

/// 被標記「沒有聲音資料」的指定裝置：根本不去開它，同樣的空錄才不會原樣重演（spec §5.7）。
@Test func aDeviceMarkedNoDataIsSkippedWithoutOpeningIt() throws {
    let fake = FakeDevices()
    let r = try fake.run(select(blackHole), marks: marked(noData: blackHole.uid))
    #expect(!fake.openCalls.contains(blackHole.uid))
    #expect(r.handle == jack.uid)
    #expect(r.note == .fallback(.noData(name: "BlackHole 2ch")))
}

/// 被標記的指定裝置剛好就是系統預設：沒有東西可退，照常開它，不顯示「改用系統預設」（spec §5.6 第 2 步但書）。
@Test func aMarkedDeviceThatIsAlsoTheSystemDefaultIsOpenedWithoutClaimingAFallback() throws {
    let fake = FakeDevices()
    let r = try fake.run(select(jack), marks: marked(noData: jack.uid))
    #expect(r.handle == jack.uid)
    #expect(r.note == .defaultHadNoData(name: "外接麥克風"))
    #expect(fake.openCalls == [jack.uid])
}

@Test func aSelectedDefaultDeviceThatFailsIsNotRetried() {
    let fake = FakeDevices()
    fake.failing = [jack.uid]
    #expect(throws: AudioCaptureStartError.openFailed(name: "外接麥克風")) { try fake.run(select(jack)) }
    #expect(fake.openCalls == [jack.uid], "系統預設就是剛才開不起來的那個，不重試")
}

@Test func aMissingDeviceWithNoSystemDefaultThrows() {
    let fake = FakeDevices(connected: [], systemDefault: nil)
    #expect(throws: AudioCaptureStartError.noInputDevice) {
        try fake.run(.device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風"))
    }
}

@Test func fallingBackToADefaultThatAlsoFailsThrows() {
    let fake = FakeDevices()
    fake.failing = [builtIn.uid, jack.uid]
    #expect(throws: AudioCaptureStartError.openFailed(name: "外接麥克風")) { try fake.run(select(builtIn)) }
    #expect(fake.openCalls == [builtIn.uid, jack.uid])
}

@Test func devicesAreMatchedByUIDNotByName() throws {
    let twinA = AudioInputDevice(uid: "U-A", name: "USB Mic", kind: .usb)
    let twinB = AudioInputDevice(uid: "U-B", name: "USB Mic", kind: .usb)
    let fake = FakeDevices(connected: [twinA, twinB, jack])
    let r = try fake.run(.device(uid: "U-B", lastKnownName: "USB Mic"))
    #expect(r.handle == "U-B")
    #expect(fake.openCalls == ["U-B"])
}

// MARK: - HUD 字樣（spec §6.3）

@Test func hudTextForEachNote() {
    #expect(AudioInputNote.fallback(.missing(name: "AirPods Pro")).hudText == "改用系統預設（找不到 AirPods Pro）")
    #expect(AudioInputNote.fallback(.openFailed(name: "AirPods Pro")).hudText == "改用系統預設（無法開啟 AirPods Pro）")
    #expect(AudioInputNote.fallback(.noData(name: "AirPods Pro")).hudText == "改用系統預設（AirPods Pro 沒有聲音資料）")
    #expect(AudioInputNote.defaultHadNoData(name: "外接麥克風").hudText == "上次 外接麥克風 沒有聲音資料")
}

// MARK: - 熱鍵的權限閘門（spec §5.8）

@Test func permissionGateDecisions() {
    #expect(MicrophonePermissionGate.decide(.authorized) == .proceed)
    #expect(MicrophonePermissionGate.decide(.notDetermined) == .requestAccessAndNotify("已請求麥克風權限，允許後再按一次"))
    #expect(MicrophonePermissionGate.decide(.denied) == .notify("麥克風權限未開啟：系統設定 › 隱私權與安全性 › 麥克風"))
}

// MARK: - HUD 狀態是否在收音中

@Test func onlyTheFourCapturingStatesCountAsRecording() {
    let recording: [HUDState] = [
        .listening(mode: .hold, volatile: ""), .selectionListening(mode: .locked, volatile: "x"),
        .cliListening(volatile: "", loadingModel: false), .noSpeechDetected(mode: .hold),
    ]
    let notRecording: [HUDState] = [.hidden, .lingering, .transcribing, .loadingModel, .notice("n"), .diff([])]
    // 先算出來再交給 #expect：巨集展開 allSatisfy／contains(where:) 這種 rethrows 呼叫會被當成可能拋錯
    let allRecording = recording.allSatisfy { $0.isRecording }
    let anyNotRecordingCounts = notRecording.contains { $0.isRecording }
    #expect(allRecording)
    #expect(!anyNotRecordingCounts)
}
