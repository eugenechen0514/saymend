import AVFoundation
import Testing
@testable import SaymendCore

/// 一包 48 kHz 單聲道 Float32，樣本值從 `start` 開始遞增（用來檢查順序與數值完全保留）。
private func buffer(frames: Int, startingAt start: Float = 0, sampleRate: Double = 48_000,
                    channels: AVAudioChannelCount = 1, interleaved: Bool = false) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                               channels: channels, interleaved: interleaved)!
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1)))!
    b.frameLength = AVAudioFrameCount(frames)
    if let data = b.floatChannelData {
        let stride = interleaved ? Int(channels) : 1
        for i in 0..<frames { data[0][i * stride] = start + Float(i) }
    }
    return b
}

private func samples(of chunk: AudioChunk) -> [Float] {
    let b = chunk.buffer
    return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
}

@Test func smallBuffersAreGroupedIntoHundredMillisecondChunksAndTheTailIsFlushed() {
    var agg = AudioChunkAggregator()
    var chunks: [AudioChunk] = []
    for i in 0..<30 {
        let r = agg.append(buffer(frames: 512, startingAt: Float(i * 512)))
        #expect(r.accepted)
        chunks += r.chunks
    }
    #expect(chunks.map { Int($0.buffer.frameLength) } == [4_800, 4_800, 4_800])
    let tail = agg.flush()
    #expect(tail.map { Int($0.buffer.frameLength) } == 960)
    let total = chunks.reduce(0) { $0 + Int($1.buffer.frameLength) } + Int(tail?.buffer.frameLength ?? 0)
    #expect(total == 30 * 512)
    #expect(agg.acceptedFrames == 30 * 512)
}

@Test func samplesAreKeptInOrderWithExactValues() {
    var agg = AudioChunkAggregator()
    var out: [Float] = []
    for i in 0..<12 { out += agg.append(buffer(frames: 512, startingAt: Float(i * 512))).chunks.flatMap(samples) }
    if let tail = agg.flush() { out += samples(of: tail) }
    #expect(out == (0..<(12 * 512)).map(Float.init))
}

@Test func aBufferLargerThanAChunkIsSplitAndTheRestIsKept() {
    var agg = AudioChunkAggregator()
    let r = agg.append(buffer(frames: 10_000))
    #expect(r.chunks.map { Int($0.buffer.frameLength) } == [4_800, 4_800])
    #expect(agg.flush().map { Int($0.buffer.frameLength) } == 400)
}

@Test func flushReturnsNilWhenThereIsNothingLeft() {
    var empty = AudioChunkAggregator()
    #expect(empty.flush() == nil)

    var exact = AudioChunkAggregator()
    #expect(exact.append(buffer(frames: 4_800)).chunks.count == 1)
    #expect(exact.flush() == nil, "剛好湊滿之後沒有尾巴")
}

@Test func flushingTwiceOnlyHandsOverTheTailOnce() {
    var agg = AudioChunkAggregator()
    _ = agg.append(buffer(frames: 100))
    #expect(agg.flush() != nil)
    #expect(agg.flush() == nil)
}

@Test(arguments: [
    (44_100.0, AVAudioChannelCount(1)),   // 取樣率不對
    (48_000.0, AVAudioChannelCount(2)),   // 聲道數不對
])
func buffersInAnotherFormatAreRejectedAndCounted(sampleRate: Double, channels: AVAudioChannelCount) {
    var agg = AudioChunkAggregator()
    let r = agg.append(buffer(frames: 4_800, sampleRate: sampleRate, channels: channels))
    #expect(!r.accepted)
    #expect(r.chunks.isEmpty)
    #expect(agg.droppedBuffers == 1)
    #expect(agg.acceptedFrames == 0)
    #expect(agg.flush() == nil)
}

@Test func int16BuffersAreRejected() {
    var agg = AudioChunkAggregator()
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: false)!
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
    b.frameLength = 512
    #expect(!agg.append(b).accepted)
    #expect(agg.droppedBuffers == 1)
}

@Test func emptyBuffersAreAcceptedButAddNoFrames() {
    var agg = AudioChunkAggregator()
    let r = agg.append(buffer(frames: 0))
    #expect(r.accepted)
    #expect(r.chunks.isEmpty)
    #expect(agg.acceptedFrames == 0)
    #expect(agg.flush() == nil)
}

@Test func chunksUseTheFixedOutputFormat() {
    var agg = AudioChunkAggregator()
    let chunk = try! #require(agg.append(buffer(frames: 4_800)).chunks.first)
    #expect(chunk.buffer.format == AudioChunkAggregator.format)
    #expect(chunk.buffer.frameLength == 4_800)
}

/// 單聲道時「交錯」與「非交錯」的樣本排列相同；AVCaptureAudioDataOutput 有時會標成交錯。
@Test func interleavedMonoBuffersAreReadCorrectly() {
    var agg = AudioChunkAggregator()
    let r = agg.append(buffer(frames: 4_800, startingAt: 7, interleaved: true))
    #expect(r.accepted)
    #expect(r.chunks.first.map(samples) == (0..<4_800).map { Float($0) + 7 })
}

/// 下游會在別的執行緒延後讀 chunk，所以 chunk 不能和輸入共用記憶體。
@Test func chunksDoNotShareMemoryWithTheInputBuffer() {
    var agg = AudioChunkAggregator()
    let input = buffer(frames: 4_800)
    let chunk = try! #require(agg.append(input).chunks.first)
    input.floatChannelData![0][0] = -999
    #expect(samples(of: chunk)[0] == 0)
}
