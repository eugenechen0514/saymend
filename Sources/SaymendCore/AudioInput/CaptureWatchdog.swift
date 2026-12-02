import Foundation

/// 收音是否已停止送資料（輸入裝置 spec §5.7）。
///
/// 這是 spec §3.1「0 frame、沒有錯誤」在新收音路線上的防線：session 顯示在跑卻沒有資料時，
/// 最多 `firstBufferTimeout` 秒後這一段會被收尾，裝置被標記為「沒有聲音資料」。
/// 時間由呼叫端以**單調時鐘**（秒）傳入，不用 `Date`。
public struct CaptureWatchdog: Equatable, Sendable {
    /// 開始收音後這麼久還一包都沒有 → 判定。3 秒是給藍牙切換通話模式的餘裕
    /// （2026-12-01 量到 iPhone 第一次連上，首包要 1.6 秒）。改動時同步改 spec §5.7。
    public static let firstBufferTimeout: TimeInterval = 3.0
    /// 收過資料後，連續這麼久沒有新的一包 → 判定。正常情況每 10.7 ms 就有一包。改動時同步改 spec §5.7。
    public static let stallTimeout: TimeInterval = 1.0

    public enum Verdict: Equatable, Sendable {
        case healthy
        /// 開始後一包都沒收到
        case noFirstBuffer
        /// 收過資料，之後斷了
        case stalled
    }

    /// 開始收音的時間（`startRunning()` 返回時）
    public let startedAt: TimeInterval

    public init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    /// - Parameter lastBufferAt: 最後一個**被接受且有資料**的包的時間；nil＝還沒收到任何一包
    public func verdict(lastBufferAt: TimeInterval?, now: TimeInterval) -> Verdict {
        guard let last = lastBufferAt else {
            return now - startedAt >= Self.firstBufferTimeout ? .noFirstBuffer : .healthy
        }
        return now - last >= Self.stallTimeout ? .stalled : .healthy
    }
}
