import Testing
@testable import SaymendCore

private let dog = CaptureWatchdog(startedAt: 100)

/// 門檻值本身釘住：改動要同時改 spec §5.7（藍牙、iPhone 的首包時間是依這個值評估的）。
@Test func thresholdsArePinned() {
    #expect(CaptureWatchdog.firstBufferTimeout == 3.0)
    #expect(CaptureWatchdog.stallTimeout == 1.0)
}

@Test func noFirstBufferIsJudgedAtExactlyThreeSeconds() {
    #expect(dog.verdict(lastBufferAt: nil, now: 102.99) == .healthy)
    #expect(dog.verdict(lastBufferAt: nil, now: 103.0) == .noFirstBuffer)
    #expect(dog.verdict(lastBufferAt: nil, now: 110) == .noFirstBuffer)
}

@Test func aStallIsJudgedAtExactlyOneSecondAfterTheLastBuffer() {
    #expect(dog.verdict(lastBufferAt: 105, now: 105.99) == .healthy)
    #expect(dog.verdict(lastBufferAt: 105, now: 106.0) == .stalled)
}

/// 第一包很晚才到（2.9 秒），之後資料一直有：不會因為 startedAt 很久以前就被判定。
@Test func aLateFirstBufferFollowedBySteadyDataStaysHealthy() {
    #expect(dog.verdict(lastBufferAt: 102.9, now: 103.5) == .healthy)
    #expect(dog.verdict(lastBufferAt: 159.99, now: 160.0) == .healthy)
}

@Test func steadyDataIsHealthyNoMatterHowLongTheSessionRuns() {
    #expect(dog.verdict(lastBufferAt: 999.99, now: 1_000) == .healthy)
}
