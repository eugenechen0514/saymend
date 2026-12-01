import AVFoundation
import SaymendCore

/// AVFoundation 與 Core 輸入裝置型別之間的對照（輸入裝置 plan T8、T9 共用）。
enum AudioCaptureDevices {
    /// 列出所有輸入裝置（含虛擬裝置與 iPhone 麥克風）。**冷啟動第一次很貴**（實驗 324 ms），
    /// 所以只給 `AudioDeviceCatalog` 用；開麥（`AudioCapture.start()`）裡不呼叫它（spec §5.6 第 2 步）。
    static func discoverAll() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external],
                                         mediaType: .audio, position: .unspecified).devices
    }

    static func inputDevice(_ device: AVCaptureDevice) -> AudioInputDevice {
        AudioInputDevice(uid: device.uniqueID, name: device.localizedName,
                         kind: AudioInputKind(transportType: UInt32(bitPattern: device.transportType)))
    }

    /// 依 UID 找**接著的**輸入裝置；不在、或不是音訊裝置就回 nil。
    static func connectedDevice(uid: String) -> AVCaptureDevice? {
        guard let device = AVCaptureDevice(uniqueID: uid), device.isConnected,
              device.hasMediaType(.audio) else { return nil }
        return device
    }

    /// 目前的系統預設輸入（與 Core Audio 的 `kAudioHardwarePropertyDefaultInputDevice` 相同，spec §3.2 實驗確認）
    static func systemDefault() -> AVCaptureDevice? {
        AVCaptureDevice.default(for: .audio)
    }

    static func authorization() -> MicrophoneAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }
}
