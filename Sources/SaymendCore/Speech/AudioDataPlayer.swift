import AVFoundation
import Foundation

/// 用 `AVAudioPlayer` 播一段 mp3，播完才回傳。取消時停止播放並拋出 `CancellationError`。
/// 播放器一律在 main thread 上建立與操作（delegate 的回呼也在 main thread）。
public struct AudioDataPlayer: AudioPlaying {
    public init() {}

    public func play(_ audio: Data) async throws {
        try Task.checkCancellation()
        let playback = await Playback()
        try await withTaskCancellationHandler {
            try await playback.run(audio)
        } onCancel: {
            Task { @MainActor in playback.stop() }
        }
    }
}

@MainActor
private final class Playback: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var continuation: CheckedContinuation<Void, Error>?
    private var stopped = false

    func run(_ audio: Data) async throws {
        let player: AVAudioPlayer
        do {
            player = try AVAudioPlayer(data: audio, fileTypeHint: AudioFormatSniffer.fileType(of: audio)?.rawValue)
        } catch {
            throw SpeechError.badAudio(error.localizedDescription)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if stopped {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.player = player
            self.continuation = continuation
            player.delegate = self
            if !player.play() {
                finish(.failure(SpeechError.badAudio("播放器沒有開始播放")))
            }
        }
    }

    func stop() {
        stopped = true
        player?.stop()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        player?.delegate = nil
        player = nil
        continuation.resume(with: result)
    }

    // 文件沒有保證回呼在哪條執行緒，一律排回 main
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                finish(flag ? .success(()) : .failure(SpeechError.badAudio("播放中斷")))
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let message = error?.localizedDescription ?? "解碼失敗"
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                finish(.failure(SpeechError.badAudio(message)))
            }
        }
    }
}

/// 依檔頭判斷音訊格式（服務可能回 mp3 或 wav）。認不出來就交給 AVAudioPlayer 自己猜。
enum AudioFormatSniffer {
    static func fileType(of data: Data) -> AVFileType? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 12, bytes[0...3] == [0x52, 0x49, 0x46, 0x46], bytes[8...11] == [0x57, 0x41, 0x56, 0x45] {
            return .wav   // "RIFF....WAVE"
        }
        if bytes.count >= 3, bytes[0...2] == [0x49, 0x44, 0x33] { return .mp3 }   // "ID3"
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 { return .mp3 }   // MPEG frame sync
        return nil
    }
}
