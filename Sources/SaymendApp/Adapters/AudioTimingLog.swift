import CoreAudio
import Foundation
import os

/// 收音的計時與事件紀錄（spec §8.3）。現行做法與新做法共用同一格式，實機驗收才能直接比對。
/// 看紀錄：`log show --last 30m --predicate 'subsystem == "io.saymend.app" AND category == "audio"' --style compact`
enum AudioTimingLog {
    static let log = Logger(subsystem: "io.saymend.app", category: "audio")

    /// 單調時鐘的「現在」（秒）。計時一律用它，不用 Date。
    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func ms(since t: TimeInterval) -> Int { Int(((now() - t) * 1000).rounded()) }

    static func start(device: String, totalMs: Int, detail: String) {
        log.notice("start device=\(device, privacy: .public) total=\(totalMs, privacy: .public)ms \(detail, privacy: .public)")
    }

    static func firstBuffer(device: String, ms: Int) {
        log.notice("firstBuffer device=\(device, privacy: .public) after=\(ms, privacy: .public)ms")
    }

    static func stop(trigger: String, ms: Int, detail: String = "") {
        log.notice("stop trigger=\(trigger, privacy: .public) duration=\(ms, privacy: .public)ms \(detail, privacy: .public)")
    }

    static func event(_ message: String) {
        log.notice("\(message, privacy: .public)")
    }

    /// 系統預設輸入裝置的名稱（直接問 Core Audio，不經 AVCaptureDevice 的裝置列舉，成本很低）。
    /// 只給現行做法的紀錄用：它不知道自己開的是哪個裝置。
    static func systemDefaultInputName() -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var deviceID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != 0 else { return "?" }
        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
              let cf = name?.takeRetainedValue() else { return "?" }
        return cf as String
    }
}
