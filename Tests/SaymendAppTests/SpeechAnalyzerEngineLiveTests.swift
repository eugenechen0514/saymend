import Foundation
import Speech
import Testing
import SaymendCore
@testable import SaymendApp

/// SpeechAnalyzer 引擎的實機測試：要真的 Speech framework 與已安裝的 zh-TW 模型，沒辦法用假物件測。
/// **預設跳過**，跟收音實機測試共用 `SAYMEND_LIVE_AUDIO=1`，且模型沒裝好也跳過（不在測試裡下載）：
///
///     SAYMEND_LIVE_AUDIO=1 swift test --filter SpeechAnalyzerEngineLiveTests
@Suite(.enabled {
    guard ProcessInfo.processInfo.environment["SAYMEND_LIVE_AUDIO"] == "1" else { return false }
    // 不用 `AssetInventory.status(forModules:)`：測試行程裡模型明明裝好了，它還是回 `.supported`
    return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == "zh-TW" }
})
struct SpeechAnalyzerEngineLiveTests {
    /// 把事件串流讀到結束；`timeout` 內沒結束就回 nil（代表引擎卡住）
    private func collect(_ events: AsyncStream<TranscriptEvent>, timeout: Duration) async -> [TranscriptEvent]? {
        await withTaskGroup(of: [TranscriptEvent]?.self) { group in
            group.addTask {
                var all: [TranscriptEvent] = []
                for await event in events { all.append(event) }
                return all
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 輸入裝置 watchdog 判定沒有聲音資料、或開麥後還沒收到資料就斷線時，音訊串流一包都沒有就結束了。
    /// 這時 `transcriber.results` 永遠不會自己結束；引擎若照常等它，聽寫會一直卡在辨識中（2026-12-02 實機驗收撞到）。
    @Test func audioThatEndsWithoutAnyChunkStillEndsTheTranscript() async throws {
        let (audio, input) = AsyncStream.makeStream(of: AudioChunk.self)
        input.finish()

        let events = SpeechAnalyzerEngine().start(audio: audio, localeIdentifier: "zh-TW")
        let collected = await collect(events, timeout: .seconds(15))

        let all = try #require(collected, "事件串流 15 秒內沒有結束：引擎卡在等辨識結果")
        let finalized = all.filter { if case .finalized = $0 { return true } else { return false } }
        #expect(finalized.isEmpty)
    }
}
