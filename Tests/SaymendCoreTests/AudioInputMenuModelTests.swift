import Testing
@testable import SaymendCore

// 實驗機上真實存在的幾種裝置（名稱與 UID 取自 2026-12-01 的裝置清單）
private let jack = AudioInputDevice(uid: "BuiltInHeadphoneInputDevice", name: "外接麥克風", kind: .builtIn)
private let builtIn = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro的麥克風", kind: .builtIn)
private let iPhone = AudioInputDevice(uid: "EABE9492-E126-42AF-908D-F5E800000003", name: "eugene 16p麥克風", kind: .continuity)
private let blackHole = AudioInputDevice(uid: "BlackHole2ch_UID", name: "BlackHole 2ch", kind: .virtual)
private let soundSiphon = AudioInputDevice(uid: "com.staticz.audio.soundsiphon.masterInput", name: "Sound Siphon", kind: .virtual)
private let airPods = AudioInputDevice(uid: "AA-BB-CC-DD-EE-FF:input", name: "AirPods Pro", kind: .bluetooth)
private let aggregate = AudioInputDevice(uid: "~:AMS2_Aggregate:0", name: "聚合裝置", kind: .aggregate)
private let usbMic = AudioInputDevice(uid: "AppleUSBAudioEngine:Blue:Yeti:1", name: "Yeti", kind: .usb)

private let allDevices = [blackHole, iPhone, jack, soundSiphon, builtIn, airPods, aggregate, usbMic]

private func model(_ selection: AudioInputSelection, devices: [AudioInputDevice] = allDevices,
                   systemDefault: AudioInputDevice? = jack, marks: AudioInputMarks = AudioInputMarks()) -> AudioInputMenuModel {
    AudioInputMenuModel(devices: devices, systemDefault: systemDefault, selection: selection, marks: marks)
}

private func allRows(_ m: AudioInputMenuModel) -> [AudioInputMenuModel.Row] {
    [m.systemDefaultRow] + (m.missingRow.map { [$0] } ?? []) + m.physicalRows + m.virtualRows
}

private func select(_ d: AudioInputDevice) -> AudioInputSelection {
    .device(uid: d.uid, lastKnownName: d.name)
}

// MARK: - 分組與排序

@Test func virtualDevicesAreGroupedSeparatelyAndAggregatesStayPhysical() {
    let m = model(.systemDefault)
    #expect(Set(m.virtualRows.map(\.id)) == [blackHole.uid, soundSiphon.uid])
    #expect(Set(m.physicalRows.map(\.id)) == [jack.uid, builtIn.uid, iPhone.uid, airPods.uid, aggregate.uid, usbMic.uid])
}

@Test func rowsAreSortedByNameWithinEachGroup() {
    let m = model(.systemDefault)
    let physicalNames = m.physicalRows.map(\.title)
    #expect(physicalNames == physicalNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    #expect(m.virtualRows.map(\.title) == ["BlackHole 2ch", "Sound Siphon"])
}

@Test func devicesWithTheSameNameAreBothListedInStableUIDOrder() {
    let a = AudioInputDevice(uid: "U-2", name: "USB Mic", kind: .usb)
    let b = AudioInputDevice(uid: "U-1", name: "USB Mic", kind: .usb)
    let m = model(.device(uid: "U-2", lastKnownName: "USB Mic"), devices: [a, b])
    #expect(m.physicalRows.map(\.id) == ["U-1", "U-2"])
    #expect(m.physicalRows.map(\.isChecked) == [false, true], "以 UID 打勾，不會兩個同名的都打勾")
}

// MARK: - 打勾

@Test(arguments: [
    AudioInputSelection.systemDefault,
    .device(uid: "BuiltInMicrophoneDevice", lastKnownName: "MacBook Pro的麥克風"),
    .device(uid: "BlackHole2ch_UID", lastKnownName: "BlackHole 2ch"),
    .device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風"),
])
func exactlyOneRowIsChecked(selection: AudioInputSelection) {
    let m = model(selection)
    let checked = allRows(m).filter(\.isChecked)
    #expect(checked.count == 1)
    #expect(checked.first?.selection == selection)
}

@Test func menuTitlesCarryTheCheckmarkPrefix() {
    let m = model(select(builtIn))
    #expect(m.systemDefaultRow.menuTitle == "   系統預設（目前：外接麥克風）")
    #expect(m.physicalRows.first { $0.id == builtIn.uid }?.menuTitle == "✓ MacBook Pro的麥克風")
}

// MARK: - 系統預設那一列

@Test func systemDefaultRowShowsTheCurrentDefaultDevice() {
    #expect(model(.systemDefault, systemDefault: iPhone).systemDefaultRow.title == "系統預設（目前：eugene 16p麥克風）")
    #expect(model(.systemDefault, systemDefault: nil).systemDefaultRow.title == "系統預設（目前：沒有輸入裝置）")
}

// MARK: - 不在的裝置

@Test func aMissingSelectedDeviceStaysListedAndChecked() {
    let m = model(.device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風"))
    let missing = try! #require(m.missingRow)
    #expect(missing.title == "拔掉的麥克風（未連接）")
    #expect(missing.menuTitle == "✓ 拔掉的麥克風（未連接，改用系統預設）")
    #expect(missing.isChecked)
    #expect(missing.selection == .device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風"))
}

@Test func thereIsNoMissingRowWhenTheSelectionIsPresentOrSystemDefault() {
    #expect(model(.systemDefault).missingRow == nil)
    #expect(model(select(blackHole)).missingRow == nil)
}

// MARK: - 提示

@Test func systemDefaultSelectionHasNoHints() {
    var marks = AudioInputMarks()
    marks.markNoData(jack.uid)
    marks.markOpenFailed(jack.uid)
    #expect(model(.systemDefault, marks: marks).hints.isEmpty)
}

@Test func missingDeviceHint() {
    let hints = model(.device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風")).hints
    #expect(hints == [.init(id: "missing", text: "找不到 拔掉的麥克風，聽寫時會改用系統預設。",
                            tone: .warning, retrySelection: nil)])
}

@Test func noDataHintCarriesARetrySelection() {
    var marks = AudioInputMarks()
    marks.markNoData(builtIn.uid)
    let hints = model(select(builtIn), marks: marks).hints
    #expect(hints == [.init(id: "noData", text: "MacBook Pro的麥克風 上次沒有送出聲音資料，聽寫時會改用系統預設。",
                            tone: .warning, retrySelection: select(builtIn))])
}

@Test func openFailedHint() {
    var marks = AudioInputMarks()
    marks.markOpenFailed(builtIn.uid)
    let hints = model(select(builtIn), marks: marks).hints
    #expect(hints == [.init(id: "openFailed", text: "上次聽寫無法開啟 MacBook Pro的麥克風，改用了系統預設。",
                            tone: .warning, retrySelection: nil)])
}

/// 選的裝置就是系統預設時沒有東西可退（spec §5.6 第 2、5 步），提示不能說「會改用系統預設」。
@Test func hintsDoNotPromiseAFallbackWhenTheSelectedDeviceIsTheSystemDefault() {
    var marks = AudioInputMarks()
    marks.markNoData(jack.uid)
    marks.markOpenFailed(jack.uid)
    let texts = model(select(jack), systemDefault: jack, marks: marks).hints.map(\.text)
    #expect(texts == ["外接麥克風 上次沒有送出聲音資料。", "上次聽寫無法開啟 外接麥克風。"])
}

@Test func bluetoothHint() {
    let hints = model(select(airPods)).hints
    #expect(hints.map(\.id) == ["bluetooth"])
    #expect(hints.first?.tone == .info)
    #expect(hints.first?.text == "藍牙耳機當麥克風時通常會切到通話模式，收音和播放的音質都會下降。")
}

@Test func virtualHintIsOnlyForVirtualDevicesNotAggregates() {
    #expect(model(select(blackHole)).hints.map(\.id) == ["virtual"])
    #expect(model(select(blackHole)).hints.first?.text == "虛擬裝置收的是其他 App 送進來的聲音，不是你的麥克風。")
    #expect(model(select(aggregate)).hints.isEmpty)
}

@Test func onlyTheNoDataHintHasARetryButton() {
    var marks = AudioInputMarks()
    marks.markNoData(airPods.uid)
    marks.markOpenFailed(airPods.uid)
    let hints = model(select(airPods), marks: marks).hints
    #expect(hints.map(\.id) == ["noData", "openFailed", "bluetooth"])
    #expect(hints.map { $0.retrySelection != nil } == [true, false, false])
}

@Test func marksOnOtherDevicesDoNotProduceHints() {
    var marks = AudioInputMarks()
    marks.markNoData(builtIn.uid)
    marks.markOpenFailed(builtIn.uid)
    #expect(model(select(usbMic), marks: marks).hints.isEmpty)
}
