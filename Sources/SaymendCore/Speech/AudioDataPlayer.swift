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
            player = try AVAudioPlayer(data: audio, fileTypeHint: AVFileType.mp3.rawValue)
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
