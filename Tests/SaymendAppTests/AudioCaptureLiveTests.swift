import AudioToolbox
import AVFoundation
import Foundation
import Testing
import SaymendCore
@testable import SaymendApp

/// 收音元件的實機測試（輸入裝置 plan T10）。AVFoundation 的接線沒辦法用假物件測，所以用 BlackHole（虛擬裝置，
/// 不會打開實體麥克風）實際收音。**預設跳過**，要 `SAYMEND_LIVE_AUDIO=1`、裝了 BlackHole、拿得到麥克風授權才跑：
///
///     SAYMEND_LIVE_AUDIO=1 swift test --filter AudioCaptureLiveTests
///
/// 注意：「找不到裝置 → 改用系統預設」與「沒有聲音資料 → 下一次改用系統預設」兩條會打開**系統預設的實體麥克風**約 1 秒。
private let blackHoleUID = "BlackHole2ch_UID"

@MainActor
@Suite(.serialized, .enabled {
    // 不能寫成 a && b && await c：&& 的右邊是同步的 autoclosure，放不進 await
    guard ProcessInfo.processInfo.environment["SAYMEND_LIVE_AUDIO"] == "1",
          AVCaptureDevice(uniqueID: blackHoleUID) != nil else { return false }
    // 測試行程第一次跑時授權是 .notDetermined，start() 會直接拋錯而不跳視窗，所以先在這裡請求；拿不到就整組跳過
    return await AVCaptureDevice.requestAccess(for: .audio)
})
struct AudioCaptureLiveTests {
    /// 在背景把串流讀完，記下收到的 chunk 與串流是否已結束。
    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [AudioChunk] = []
        private var finished = false

        init(_ stream: AsyncStream<AudioChunk>) {
            Task.detached {
                for await chunk in stream { self.lock.withLock { self.chunks.append(chunk) } }
                self.lock.withLock { self.finished = true }
            }
        }

        var snapshot: (chunks: [AudioChunk], finished: Bool) { lock.withLock { (chunks, finished) } }
    }

    struct Rig {
        let capture: AudioCapture
        let catalog: AudioDeviceCatalog
        let notes: NoteRecorder
    }

    final class NoteRecorder {
        private(set) var notes: [String?] = []
        func record(_ note: String?) { notes.append(note) }
        var last: String?? { notes.last }
    }

    func makeRig(selection: AudioInputSelection) -> Rig {
        let suite = "test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(defaults: defaults, secrets: InMemorySecretStore())
        let catalog = AudioDeviceCatalog(settings: settings, observeHardware: false)
        catalog.select(selection)
        let capture = AudioCapture(settings: settings, catalog: catalog, environment: [:])
        let notes = NoteRecorder()
        capture.onInputNote = { notes.record($0) }
        return Rig(capture: capture, catalog: catalog, notes: notes)
    }

    /// 等條件成立（期間讓出 main，main.async 送回的音量與 watchdog 計時器才跑得動）
    @discardableResult
    func waitUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    static let blackHole = AudioInputSelection.device(uid: blackHoleUID, lastKnownName: "BlackHole 2ch")

    // MARK: -

    @Test func blackHoleDeliversFixedFormatChunksAndHandsOverTheTail() async throws {
        let rig = makeRig(selection: Self.blackHole)
        let collector = Collector(try rig.capture.start())
        try #require(await waitUntil(seconds: 2) { collector.snapshot.chunks.count >= 3 })
        rig.capture.stop()
        try #require(await waitUntil(seconds: 1) { collector.snapshot.finished })

        let chunks = collector.snapshot.chunks
        #expect(chunks.allSatisfy { $0.buffer.format == AudioChunkAggregator.format })
        #expect(chunks.dropLast().allSatisfy { $0.buffer.frameLength == 4_800 })
        let total = chunks.reduce(0) { $0 + Int($1.buffer.frameLength) }
        #expect(total == rig.capture.lastFinishedAcceptedFrames, "收尾要交出尾巴：交出的 frame 總數等於被接受的總數")
        #expect(rig.capture.lastStopTrigger == "stop")
        #expect(rig.notes.last == .some(nil), "收尾時以 nil 清掉字樣")
    }

    @Test func startingAgainWithoutStoppingFinishesTheFirstStream() async throws {
        let rig = makeRig(selection: Self.blackHole)
        let first = Collector(try rig.capture.start())
        try #require(await waitUntil(seconds: 2) { !first.snapshot.chunks.isEmpty })
        let second = Collector(try rig.capture.start())
        #expect(await waitUntil(seconds: 1) { first.snapshot.finished })
        #expect(rig.capture.lastStopTrigger == "restart")
        #expect(await waitUntil(seconds: 2) { !second.snapshot.chunks.isEmpty })
        rig.capture.stop()
    }

    /// 會打開系統預設的實體麥克風約 1 秒。
    @Test func aMissingDeviceFallsBackToTheSystemDefaultWithANote() async throws {
        let rig = makeRig(selection: .device(uid: "GONE-UID", lastKnownName: "拔掉的麥克風"))
        let collector = Collector(try rig.capture.start())
        #expect(rig.notes.last == .some("改用系統預設（找不到 拔掉的麥克風）"))
        #expect(await waitUntil(seconds: 2) { !collector.snapshot.chunks.isEmpty })
        rig.capture.stop()
    }

    /// 現行做法（AVAudioConverter 沒開 downmix）只取第 1 聲道；新做法要把右聲道也混進來（spec §9）。
    @Test func aRightOnlySignalIsMixedIntoTheMonoOutput() async throws {
        let tone = RightOnlyTone()
        try #require(tone.start(deviceUID: blackHoleUID), "AudioQueue 要能把聲音送進 BlackHole")
        defer { tone.stop() }
        try? await Task.sleep(for: .milliseconds(300))

        let rig = makeRig(selection: Self.blackHole)
        let collector = Collector(try rig.capture.start())
        try #require(await waitUntil(seconds: 3) { collector.snapshot.chunks.count >= 8 })
        rig.capture.stop()

        let samples = collector.snapshot.chunks.dropFirst(2).flatMap { chunk in
            Array(UnsafeBufferPointer(start: chunk.buffer.floatChannelData![0], count: Int(chunk.buffer.frameLength)))
        }
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
        #expect(rms > 0.1, "右聲道 0.354 RMS 混成單聲道應約 0.25；實際 \(rms)")
    }

    @Test func stoppingTwiceIsSafe() async throws {
        let rig = makeRig(selection: Self.blackHole)
        let collector = Collector(try rig.capture.start())
        rig.capture.stop()
        rig.capture.stop()
        #expect(await waitUntil(seconds: 1) { collector.snapshot.finished })
        #expect(rig.notes.last == .some(nil))
    }

    /// 「沒有聲音資料」整條路（spec §5.7）。後半段會打開系統預設的實體麥克風約 1 秒。
    @Test func theNoDataPathMarksTheDeviceFallsBackAndCanBeRetried() async throws {
        let rig = makeRig(selection: Self.blackHole)
        rig.capture.dropAllForDiagnostics = true

        // 1. 丟掉所有包 → watchdog 約 3 秒後自己收尾（沒有呼叫 stop()）並標記
        let first = Collector(try rig.capture.start())
        try #require(await waitUntil(seconds: 4.5) { first.snapshot.finished }, "串流要自己結束")
        #expect(rig.capture.lastStopTrigger == "watchdog(noFirstBuffer)")
        #expect(rig.catalog.marks.noData.contains(blackHoleUID))
        #expect(rig.notes.last == .some(nil))

        // 2. 下一次：被標記的 BlackHole 不開，改用系統預設並說明原因
        rig.capture.dropAllForDiagnostics = false
        _ = Collector(try rig.capture.start())
        #expect(rig.notes.last == .some("改用系統預設（BlackHole 2ch 沒有聲音資料）"))
        rig.capture.stop()

        // 3. 重選同一個裝置（「再試一次」）→ 解除標記，再開就是 BlackHole（沒有備援字樣）
        rig.catalog.select(Self.blackHole)
        #expect(!rig.catalog.marks.noData.contains(blackHoleUID))
        let third = Collector(try rig.capture.start())
        #expect(rig.notes.last == .some(nil))
        #expect(await waitUntil(seconds: 2) { !third.snapshot.chunks.isEmpty })
        rig.capture.stop()
    }
}

/// 用 AudioQueue 把「左聲道靜音、右聲道 440 Hz」播進指定的輸出裝置（不動系統預設輸出）。
final class RightOnlyTone {
    private var queue: AudioQueueRef?
    private var phase: Float = 0

    func start(deviceUID: String) -> Bool {
        var format = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var newQueue: AudioQueueRef?
        let status = AudioQueueNewOutputWithDispatchQueue(&newQueue, &format, 0,
                                                          DispatchQueue(label: "right-only-tone")) { [weak self] q, buffer in
            guard let self else { return }
            let frames = Int(buffer.pointee.mAudioDataBytesCapacity) / 8
            let samples = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
            for i in 0..<frames {
                samples[2 * i] = 0
                samples[2 * i + 1] = 0.5 * sin(self.phase)
                self.phase += 2 * .pi * 440 / 44_100
            }
            buffer.pointee.mAudioDataByteSize = UInt32(frames * 8)
            AudioQueueEnqueueBuffer(q, buffer, 0, nil)
        }
        guard status == noErr, let q = newQueue else { return false }
        queue = q
        var uid = deviceUID as CFString
        guard AudioQueueSetProperty(q, kAudioQueueProperty_CurrentDevice, &uid,
                                    UInt32(MemoryLayout<CFString>.size)) == noErr else { return false }
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            AudioQueueAllocateBuffer(q, 8 * 2_048, &buffer)
            guard let buffer else { return false }
            buffer.pointee.mAudioDataByteSize = 8 * 2_048
            memset(buffer.pointee.mAudioData, 0, 8 * 2_048)
            AudioQueueEnqueueBuffer(q, buffer, 0, nil)
        }
        return AudioQueueStart(q, nil) == noErr
    }

    func stop() {
        guard let q = queue else { return }
        AudioQueueStop(q, true)
        AudioQueueDispose(q, true)
        queue = nil
    }
}
