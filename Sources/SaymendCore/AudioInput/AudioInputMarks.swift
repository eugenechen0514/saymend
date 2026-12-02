/// 輸入裝置的標記（輸入裝置 spec §5.7）。只存在記憶體、不寫進設定，app 重啟就清掉。
/// 由 App 的 `AudioDeviceCatalog` 持有；開麥流程（`AudioCaptureStartPlan`）與設定頁讀它。
public struct AudioInputMarks: Equatable, Sendable {
    /// watchdog 判定「沒有聲音資料」的裝置。被標記的指定裝置，下一次開麥直接改用系統預設。
    public private(set) var noData: Set<String> = []
    /// 上一次指定裝置開不起來的 UID（只記最近一個；只用來在設定頁顯示「上次聽寫無法開啟」）
    public private(set) var lastOpenFailed: String?

    public init() {}

    public mutating func markNoData(_ uid: String) {
        noData.insert(uid)
    }

    public mutating func markOpenFailed(_ uid: String) {
        lastOpenFailed = uid
    }

    /// 開啟成功：若「上次開不起來」記的就是它，清掉
    public mutating func openSucceeded(_ uid: String) {
        if lastOpenFailed == uid { lastOpenFailed = nil }
    }

    /// 收到這個裝置的資料：解除它的「沒有聲音資料」。
    /// 只有系統預設會遇到——被標記的指定裝置之後不會再被開啟，收不到它的資料（spec §5.7）。
    public mutating func receivedData(from uid: String) {
        noData.remove(uid)
    }

    /// 裝置重新接上：給它重新來過的機會，兩種標記都解除
    public mutating func deviceConnected(_ uid: String) {
        clearAll(for: uid)
    }

    /// 使用者選了它（含重選同一個、按「再試一次」）：兩種標記都解除
    public mutating func userSelected(_ uid: String) {
        clearAll(for: uid)
    }

    private mutating func clearAll(for uid: String) {
        noData.remove(uid)
        if lastOpenFailed == uid { lastOpenFailed = nil }
    }
}
