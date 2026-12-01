import CoreAudio

/// 輸入裝置的種類，由 Core Audio transport type 判斷（輸入裝置 spec §5.2）。
/// 用途：選單分組（虛擬裝置另外一組）與提示（藍牙、虛擬）。
public enum AudioInputKind: Equatable, Hashable, Sendable {
    case builtIn
    case usb
    case bluetooth
    /// iPhone 經「接續互通相機」當麥克風
    case continuity
    /// BlackHole、Loopback 這類軟體裝置：收的是其他 App 送進來的聲音
    case virtual
    /// 使用者在「音訊 MIDI 設定」自建的聚合裝置（多半是實體麥克風的組合，**不算**虛擬裝置）
    case aggregate
    case other

    /// `transportType` 是 `AVCaptureDevice.transportType`（Int32）轉成的 UInt32，與 Core Audio 的常數同值。
    public init(transportType: UInt32) {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn:
            self = .builtIn
        case kAudioDeviceTransportTypeUSB:
            self = .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            self = .bluetooth
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            self = .continuity
        case kAudioDeviceTransportTypeVirtual:
            self = .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            self = .aggregate
        default:
            self = .other
        }
    }
}

/// 一個輸入裝置。以 `uid` 辨識，不以名稱（可能同名）。
public struct AudioInputDevice: Equatable, Hashable, Sendable {
    /// `AVCaptureDevice.uniqueID`，與 Core Audio 的 `kAudioDevicePropertyDeviceUID` 相同（spec §3.2 實驗確認）
    public let uid: String
    public let name: String
    public let kind: AudioInputKind

    public init(uid: String, name: String, kind: AudioInputKind) {
        self.uid = uid
        self.name = name
        self.kind = kind
    }
}

/// 使用者對輸入裝置的選擇。`lastKnownName` 用在裝置不在時顯示「找不到 ○○」。
public enum AudioInputSelection: Equatable, Hashable, Sendable {
    /// 每次開麥時用**當下**的系統預設輸入
    case systemDefault
    case device(uid: String, lastKnownName: String)

    public var uid: String? {
        if case .device(let uid, _) = self { return uid }
        return nil
    }
}
