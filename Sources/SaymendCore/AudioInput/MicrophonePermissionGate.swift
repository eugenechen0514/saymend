/// 熱鍵開麥前的權限閘門（輸入裝置 spec §5.8）。
///
/// 現行熱鍵路徑完全沒有權限檢查，第一次授權是靠 `AVAudioEngine` 開麥時系統自己跳提示；
/// 換成 `AVCaptureSession` 後不再依賴它，改成在熱鍵按下、轉給 controller 之前明確檢查。
/// 沒授權時不轉給 controller，放開熱鍵時 controller 沒記到按下，自然 no-op。
public enum MicrophonePermissionGate {
    public enum Decision: Equatable, Sendable {
        /// 照常轉給 controller
        case proceed
        /// 還沒問過：請求權限，並顯示這則提示（這一下不開錄）
        case requestAccessAndNotify(String)
        /// 被拒或受限：只顯示這則提示（這一下不開錄）
        case notify(String)
    }

    public static let requestedNotice = "已請求麥克風權限，允許後再按一次"
    public static let deniedNotice = "麥克風權限未開啟：系統設定 › 隱私權與安全性 › 麥克風"

    public static func decide(_ authorization: MicrophoneAuthorization) -> Decision {
        switch authorization {
        case .authorized: return .proceed
        case .notDetermined: return .requestAccessAndNotify(requestedNotice)
        case .denied: return .notify(deniedNotice)
        }
    }
}
