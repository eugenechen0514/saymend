import AVFoundation
import CoreAudio
import SaymendCore

/// 輸入裝置清單、使用者的選擇與標記（輸入裝置 spec §5.2）。選單列與設定頁都觀察它，任一邊改了另一邊馬上跟著變。
///
/// - **只有它會寫** `AppSettings.audioInputSelection`；收音元件開麥時讀設定。
/// - 列舉裝置在建立時就做一次（app 啟動時），吸收冷啟動成本（spec §3.2：第一次 324 ms），不讓第一次按熱鍵付。
/// - **只在值真的改變時才賦值** `@Published` 屬性：選單列觀察它，多餘的 publish 會讓開著的子選單被關掉（spec §6.2）。
@MainActor
final class AudioDeviceCatalog: ObservableObject {
    @Published private(set) var devices: [AudioInputDevice] = []
    @Published private(set) var systemDefault: AudioInputDevice?
    @Published private(set) var selection: AudioInputSelection
    @Published private(set) var marks = AudioInputMarks()

    var menuModel: AudioInputMenuModel {
        AudioInputMenuModel(devices: devices, systemDefault: systemDefault, selection: selection, marks: marks)
    }

    private let settings: AppSettings
    private let discover: () -> [AudioInputDevice]
    private let currentDefault: () -> AudioInputDevice?
    private var observation: HardwareObservation?

    /// - Parameters:
    ///   - discover／systemDefault：可注入（UI 測試用假的，避免碰到硬體列舉）；預設用 `AudioCaptureDevices`
    ///   - observeHardware：true 才掛上裝置插拔與系統預設變動的監聽
    init(settings: AppSettings,
         discover: @escaping () -> [AudioInputDevice] = {
             AudioCaptureDevices.discoverAll().map(AudioCaptureDevices.inputDevice)
         },
         systemDefault: @escaping () -> AudioInputDevice? = {
             AudioCaptureDevices.systemDefault().map(AudioCaptureDevices.inputDevice)
         },
         observeHardware: Bool = true) {
        self.settings = settings
        self.discover = discover
        self.currentDefault = systemDefault
        self.selection = settings.audioInputSelection
        refresh()
        if observeHardware {
            observation = HardwareObservation(
                onChange: { [weak self] in self?.refresh() },
                onConnected: { [weak self] uid in
                    self?.refresh()
                    self?.mutateMarks(uid: uid, event: "clear marks", reason: "deviceConnected") { $0.deviceConnected(uid) }
                })
        }
    }

    /// 重新列舉裝置與系統預設。只在值改變時才 publish。
    func refresh() {
        let newDevices = discover()
        if newDevices != devices { devices = newDevices }
        let newDefault = currentDefault()
        if newDefault != systemDefault { systemDefault = newDefault }
    }

    /// 使用者選了某個值（選單列、設定頁、「再試一次」都走這裡）。即使與目前相同也要呼叫：重選同一個裝置＝解除它的標記。
    func select(_ newSelection: AudioInputSelection) {
        var resolved = newSelection
        if case .device(let uid, let lastKnownName) = newSelection {
            // 名稱以清單裡目前的為準；清單裡找不到（例如選了「未連接」那列）才沿用傳進來的名稱
            let name = devices.first { $0.uid == uid }?.name ?? lastKnownName
            resolved = .device(uid: uid, lastKnownName: name)
            mutateMarks(uid: uid, event: "clear marks", reason: "userSelected") { $0.userSelected(uid) }
        }
        settings.audioInputSelection = resolved
        if resolved != selection { selection = resolved }
    }

    func markNoData(_ uid: String) {
        mutateMarks(uid: uid, event: "mark noData", reason: nil) { $0.markNoData(uid) }
    }

    func markOpenFailed(_ uid: String) {
        mutateMarks(uid: uid, event: "mark openFailed", reason: nil) { $0.markOpenFailed(uid) }
    }

    func openSucceeded(_ uid: String) {
        mutateMarks(uid: uid, event: "clear openFailed", reason: "openSucceeded") { $0.openSucceeded(uid) }
    }

    func receivedData(from uid: String) {
        mutateMarks(uid: uid, event: "clear noData", reason: "receivedData") { $0.receivedData(from: uid) }
    }

    /// 標記有改變才 publish 並記一筆紀錄（spec §8.3：標記與解除各記一筆）
    private func mutateMarks(uid: String, event: String, reason: String?, _ change: (inout AudioInputMarks) -> Void) {
        var updated = marks
        change(&updated)
        guard updated != marks else { return }
        marks = updated
        let name = devices.first { $0.uid == uid }?.name ?? "?"
        AudioTimingLog.event("\(event) uid=\(uid) name=\(name)" + (reason.map { " reason=\($0)" } ?? ""))
    }
}

/// 裝置插拔與系統預設輸入變動的監聽。獨立成非 MainActor 的類別，`deinit` 才能成對移除
/// （catalog 是 `@MainActor`，它的 deinit 碰不到 isolated 狀態）。
/// 所有 callback 都在 main queue 上觸發，內部以 `MainActor.assumeIsolated` 接回 MainActor。
/// **不要**改成 `Task { @MainActor in }`：那會把同步語意變成非同步，refresh 的時機就不確定了。
private final class HardwareObservation {
    private var notificationTokens: [NSObjectProtocol] = []
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init(onChange: @escaping @MainActor () -> Void, onConnected: @escaping @MainActor (String) -> Void) {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(forName: AVCaptureDevice.wasConnectedNotification,
                                                     object: nil, queue: .main) { note in
            let uid = (note.object as? AVCaptureDevice)?.uniqueID
            MainActor.assumeIsolated {
                if let uid { onConnected(uid) } else { onChange() }
            }
        })
        notificationTokens.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                                     object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onChange() }
        })
        // 系統預設輸入變動：使用者在「系統設定 › 聲音」改預設時，「系統預設（目前：○○）」要馬上更新
        addListener(selector: kAudioHardwarePropertyDefaultInputDevice, onChange: onChange)
        // 裝置清單變動：不依賴 AVCaptureDevice 的插拔通知（spec §9：實驗沒觀察過它們）。
        // 這條只 refresh，不做 deviceConnected——它不知道是哪個裝置接上。
        addListener(selector: kAudioHardwarePropertyDevices, onChange: onChange)
    }

    private func addListener(selector: AudioObjectPropertySelector, onChange: @escaping @MainActor () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { onChange() }
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                         DispatchQueue.main, block)
        if status == noErr {
            listeners.append((address, block))
        } else {
            AudioTimingLog.event("addListener failed selector=\(selector) status=\(status)")
        }
    }

    deinit {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                   DispatchQueue.main, block)
        }
    }
}
