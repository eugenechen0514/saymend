import AVFoundation
import os
import SaymendCore

/// 麥克風擷取（規格 §3.1）：AVAudioEngine input tap → AsyncStream<AudioChunk>；
/// 同時計算 RMS 位準供 HUD 波形。
final class AudioCapture: AudioCaptureService {
    var levelHandler: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private var continuation: AsyncStream<AudioChunk>.Continuation?

    func start() throws -> AsyncStream<AudioChunk> {
        // 計時紀錄（輸入裝置選擇 plan T0）：量出現行做法的開麥／首包／關麥耗時，作為新做法的比對基準。
        let t0 = AudioTimingLog.now()
        // 首包只記一次；tap callback 跑在音訊執行緒，旗標要上鎖。裝置名稱在計時結束後才讀（見下）。
        let firstBufferState = OSAllocatedUnfairLock<(logged: Bool, device: String)>(initialState: (false, "?"))
        let input = engine.inputNode
        // 防禦性移除：確保 bus 0 沒有前一次殘留的 tap（removeTap 對空 bus 是 no-op，冪等）。
        input.removeTap(onBus: 0)
        let format = input.outputFormat(forBus: 0)
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        self.continuation = continuation

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            let firstDevice: String? = firstBufferState.withLock { state in
                guard !state.logged else { return nil }
                state.logged = true
                return state.device
            }
            if let firstDevice {
                AudioTimingLog.firstBuffer(device: firstDevice, ms: AudioTimingLog.ms(since: t0))
            }
            // tap buffer 的 backing store 僅在此 callback 期間有效；非同步 pump 端會延後讀取，
            // 必須深拷貝一份再 yield，否則讀到被 AVAudioEngine 回收／覆寫的樣本，辨識輸入損毀。
            guard let copy = Self.copyBuffer(buffer) else { return }
            continuation.yield(AudioChunk(buffer: copy))
            if let level = Self.rmsLevel(copy) {
                DispatchQueue.main.async { self?.levelHandler?(level) }
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            // start 失敗要回滾已安裝的 tap，否則下次 installTap 在同一 bus 會拋 NSException 崩潰。
            input.removeTap(onBus: 0)
            continuation.finish()
            self.continuation = nil
            AudioTimingLog.start(device: AudioTimingLog.systemDefaultInputName(),
                                 totalMs: AudioTimingLog.ms(since: t0), detail: "impl=engine error=\(error)")
            throw error
        }
        let totalMs = AudioTimingLog.ms(since: t0)
        // 裝置名稱在計時結束後才讀，不算進開麥耗時。現行做法永遠開系統預設輸入。
        let device = AudioTimingLog.systemDefaultInputName()
        firstBufferState.withLock { $0.device = device }
        AudioTimingLog.start(device: device, totalMs: totalMs, detail: "impl=engine")
        return stream
    }

    func stop() {
        // stop() 是冪等的，沒在收音時也可能被呼叫（例如封存 session）；只有真的在收音時才記紀錄。
        let wasRunning = continuation != nil
        let t = AudioTimingLog.now()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        continuation?.finish()
        continuation = nil
        if wasRunning {
            AudioTimingLog.stop(trigger: "stop", ms: AudioTimingLog.ms(since: t), detail: "impl=engine")
        }
    }

    /// 深拷貝 tap buffer（同格式、同 frameLength），使樣本可跨執行緒延後安全讀取。
    private static func copyBuffer(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameCapacity) else { return nil }
        copy.frameLength = src.frameLength
        let channels = Int(src.format.channelCount)
        let frames = Int(src.frameLength)
        if let s = src.floatChannelData, let d = copy.floatChannelData {
            for ch in 0..<channels { memcpy(d[ch], s[ch], frames * MemoryLayout<Float>.size) }
        } else if let s = src.int16ChannelData, let d = copy.int16ChannelData {
            for ch in 0..<channels { memcpy(d[ch], s[ch], frames * MemoryLayout<Int16>.size) }
        } else if let s = src.int32ChannelData, let d = copy.int32ChannelData {
            for ch in 0..<channels { memcpy(d[ch], s[ch], frames * MemoryLayout<Int32>.size) }
        } else {
            return nil
        }
        return copy
    }

    /// 0...1 的音量位準
    private static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float? {
        guard let data = buffer.floatChannelData?[0] else { return nil }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return nil }
        var sum: Float = 0
        for i in 0..<n { sum += data[i] * data[i] }
        let rms = (sum / Float(n)).squareRoot()
        return min(1, rms * 20)   // 粗略正規化
    }
}
