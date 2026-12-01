import AVFoundation

/// 把 `AVCaptureAudioDataOutput` 每包約 512 frames 的資料湊成 4800 frames（100 ms）一包的 `AudioChunk`
/// （輸入裝置 spec §5.4）：下游（HUD 音量每秒 10 次、CLI 端點判斷、Whisper 能量窗）都是在 100 ms 一包的節奏下
/// 寫與測的，湊包讓它們感覺不到收音方式換了。
///
/// **不是 thread-safe**：呼叫端必須把它限制在單一 queue 上使用（App 端是收音的 delegate queue，spec §5.7）。
public struct AudioChunkAggregator {
    /// 輸出格式固定 48 kHz 單聲道 Float32 非交錯（spec §5.3），也是唯一接受的輸入格式。
    public static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                             channels: 1, interleaved: false)!
    public static let chunkFrames = 4_800

    public struct AppendResult {
        public let chunks: [AudioChunk]
        /// 這包是否被接受。**呼叫端只有在接受、且 frameLength > 0 時才能更新 watchdog 的「最後一包時間」**
        /// ——被丟掉的包若也算「有資料」，「0 frame、沒有錯誤」就會重演而 watchdog 看不到（spec §3.1、§5.7）。
        public let accepted: Bool
    }

    /// 格式不符而丟掉的包數（收尾時寫進紀錄；正常情況恆為 0）
    public private(set) var droppedBuffers = 0
    /// 接受（進了暫存）的總 frame 數。收尾時寫進紀錄，也用來比對「交出的 frame 總數」沒有遺漏
    public private(set) var acceptedFrames = 0

    private var pending: [Float] = []

    public init() {
        pending.reserveCapacity(Self.chunkFrames * 2)
    }

    /// 收一包，回傳湊滿的 0 到多個 chunk 與這包是否被接受。
    /// 輸入必須是 48 kHz、單聲道、Float32；單聲道時交錯與否不影響（樣本都在 `floatChannelData[0]`、間距 1）。
    /// 不符就丟掉、記數，`accepted == false`。
    public mutating func append(_ buffer: AVAudioPCMBuffer) -> AppendResult {
        let format = buffer.format
        guard format.commonFormat == .pcmFormatFloat32,
              format.sampleRate == Self.format.sampleRate,
              format.channelCount == 1,
              let samples = buffer.floatChannelData?[0] else {
            droppedBuffers += 1
            return AppendResult(chunks: [], accepted: false)
        }
        let count = Int(buffer.frameLength)
        if count > 0 {
            pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
        }
        acceptedFrames += count
        var chunks: [AudioChunk] = []
        while pending.count >= Self.chunkFrames {
            chunks.append(Self.makeChunk(pending[0..<Self.chunkFrames]))
            pending.removeFirst(Self.chunkFrames)
        }
        return AppendResult(chunks: chunks, accepted: true)
    }

    /// 交出不足一包的尾巴；沒有資料時回 nil（不交空包）。串流結束前一定要呼叫，否則最後不到 100 ms 的聲音會遺失。
    public mutating func flush() -> AudioChunk? {
        guard !pending.isEmpty else { return nil }
        defer { pending.removeAll(keepingCapacity: true) }
        return Self.makeChunk(pending[...])
    }

    /// 每個 chunk 都是獨立的一份記憶體：下游會在別的執行緒延後讀取。
    private static func makeChunk(_ samples: ArraySlice<Float>) -> AudioChunk {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: source.count)
        }
        return AudioChunk(buffer: buffer)
    }
}
