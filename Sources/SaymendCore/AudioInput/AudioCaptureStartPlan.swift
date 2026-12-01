import Foundation

/// 麥克風授權狀態（App 端由 `AVCaptureDevice.authorizationStatus(for: .audio)` 對應過來）
public enum MicrophoneAuthorization: Equatable, Sendable {
    case authorized
    case notDetermined
    /// 被拒或受限
    case denied
}

/// 改用系統預設的原因（輸入裝置 spec §5.6）
public enum AudioInputFallbackReason: Equatable, Sendable {
    /// 指定的裝置不在
    case missing(name: String)
    /// 指定的裝置在，但開不起來
    case openFailed(name: String)
    /// 指定的裝置上次 watchdog 判定沒有聲音資料
    case noData(name: String)
}

/// 這次開麥要讓使用者知道的事，顯示在錄音中的 HUD（spec §6.3）
public enum AudioInputNote: Equatable, Sendable {
    case fallback(AudioInputFallbackReason)
    /// 被標記「沒有聲音資料」的是系統預設，沒有東西可退，照常開它
    case defaultHadNoData(name: String)

    public var hudText: String {
        switch self {
        case .fallback(.missing(let name)): return "改用系統預設（找不到 \(name)）"
        case .fallback(.openFailed(let name)): return "改用系統預設（無法開啟 \(name)）"
        case .fallback(.noData(let name)): return "改用系統預設（\(name) 沒有聲音資料）"
        case .defaultHadNoData(let name): return "上次 \(name) 沒有聲音資料"
        }
    }
}

public enum AudioCaptureStartError: Error, Equatable {
    /// 麥克風未授權。**不走備援**：權限不分裝置，換系統預設也一樣打不開（spec §5.6 第 1 步）
    case notAuthorized
    /// 沒有任何輸入裝置
    case noInputDevice
    /// 最後一個能試的裝置也開不起來
    case openFailed(name: String)
}

/// 一次開啟嘗試（給紀錄用）
public struct AudioCaptureAttempt: Equatable, Sendable {
    public let device: AudioInputDevice
    public let succeeded: Bool

    public init(device: AudioInputDevice, succeeded: Bool) {
        self.device = device
        self.succeeded = succeeded
    }
}

public struct AudioCaptureStartResult<Handle> {
    /// `open` 回傳的東西（App 端是開好的 session）
    public let handle: Handle
    /// 實際開的裝置
    public let device: AudioInputDevice
    public let note: AudioInputNote?
    /// 依序嘗試開啟的裝置與成敗
    public let attempts: [AudioCaptureAttempt]
    /// 指定裝置開不起來時是它的 UID（App 據此呼叫 `markOpenFailed`）
    public let openFailedUID: String?
}

/// 開麥的決策流程（輸入裝置 spec §5.6）。「查裝置」與「開啟」由呼叫端注入，所以每條備援路徑都能單元測試；
/// App 的收音元件只負責把 AVFoundation 接上去。
public enum AudioCaptureStartPlan {
    /// - Parameters:
    ///   - lookup: 依 UID 查**接著的**裝置；不在就回 nil
    ///   - systemDefault: 目前的系統預設輸入；沒有任何輸入裝置時回 nil
    ///   - open: 開啟一個裝置；開不起來回 nil
    public static func run<Handle>(
        selection: AudioInputSelection,
        authorization: MicrophoneAuthorization,
        marks: AudioInputMarks,
        lookup: (String) -> AudioInputDevice?,
        systemDefault: () -> AudioInputDevice?,
        open: (AudioInputDevice) -> Handle?
    ) throws -> AudioCaptureStartResult<Handle> {
        // 第 1 步：權限。未授權時一次都不嘗試開啟
        guard authorization == .authorized else { throw AudioCaptureStartError.notAuthorized }

        var attempts: [AudioCaptureAttempt] = []
        func tryOpen(_ device: AudioInputDevice) -> Handle? {
            let handle = open(device)
            attempts.append(AudioCaptureAttempt(device: device, succeeded: handle != nil))
            return handle
        }
        func opened(_ handle: Handle, _ device: AudioInputDevice, note: AudioInputNote?,
                    openFailedUID: String? = nil) -> AudioCaptureStartResult<Handle> {
            AudioCaptureStartResult(handle: handle, device: device, note: note,
                                    attempts: attempts, openFailedUID: openFailedUID)
        }

        let defaultDevice = systemDefault()

        // 第 4、5 步：改開系統預設
        func fallBack(_ reason: AudioInputFallbackReason,
                      failedUID: String? = nil) throws -> AudioCaptureStartResult<Handle> {
            guard let fallbackDevice = defaultDevice else { throw AudioCaptureStartError.noInputDevice }
            // 系統預設就是剛才開不起來的那個：重試沒有意義
            if let failedUID, fallbackDevice.uid == failedUID {
                throw AudioCaptureStartError.openFailed(name: fallbackDevice.name)
            }
            guard let handle = tryOpen(fallbackDevice) else {
                throw AudioCaptureStartError.openFailed(name: fallbackDevice.name)
            }
            return opened(handle, fallbackDevice, note: .fallback(reason), openFailedUID: failedUID)
        }

        switch selection {
        case .systemDefault:
            guard let device = defaultDevice else { throw AudioCaptureStartError.noInputDevice }
            guard let handle = tryOpen(device) else { throw AudioCaptureStartError.openFailed(name: device.name) }
            let note: AudioInputNote? = marks.noData.contains(device.uid) ? .defaultHadNoData(name: device.name) : nil
            return opened(handle, device, note: note)

        case .device(let uid, let lastKnownName):
            // 第 2 步：指定的裝置不在
            guard let device = lookup(uid) else { return try fallBack(.missing(name: lastKnownName)) }
            if marks.noData.contains(uid) {
                // 它就是系統預設：沒有東西可退，照常開它（第 5 步），不顯示「改用系統預設」
                if defaultDevice?.uid == uid {
                    guard let handle = tryOpen(device) else {
                        throw AudioCaptureStartError.openFailed(name: device.name)
                    }
                    return opened(handle, device, note: .defaultHadNoData(name: device.name))
                }
                // 不開它，直接改開系統預設——同樣的空錄才不會原樣重演
                return try fallBack(.noData(name: device.name))
            }
            // 第 3、4 步：開它，開不起來就改開系統預設
            if let handle = tryOpen(device) { return opened(handle, device, note: nil) }
            return try fallBack(.openFailed(name: device.name), failedUID: uid)
        }
    }
}
