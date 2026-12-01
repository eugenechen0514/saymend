import AVFoundation
import os
import SaymendCore

/// 收音（規格 §3.1；輸入裝置 spec §5.5–§5.7）：`AVCaptureSession` → 48 kHz 單聲道 Float32 → 湊成 100 ms 一包
/// → `AsyncStream<AudioChunk>`，同時算音量給 HUD。可以指定輸入裝置；指定的裝置不在、開不起來或沒有聲音資料時改用系統預設。
///
/// **為什麼不用 `AVAudioEngine`**：在 inputNode 上指定裝置會讓 tap 靜默收到 0 frame，長期共用的 engine 換裝置會
/// 閃退（spec §3.1 實驗）。
///
/// **執行緒歸屬**（spec §5.7）：收音元件的狀態（目前的 session、世代、通知觀察、watchdog、`onInputNote`）只在 main
/// 讀寫；兩個 controller 都是 `@MainActor`，`start()`／`stop()` 一定在 main。唯一的例外是「最後一個被接受的包的時間」，
/// 由 delegate queue 寫進有鎖的欄位、main 上的 watchdog 直接讀——不經 `main.async`，main 被 AX 呼叫卡住時才不會誤判。
/// delegate queue 永遠不 `sync` 到 main；main 對 delegate queue 的 `sync` 只出現在收尾程序裡，所以不會 deadlock。
final class AudioCapture: AudioCaptureService {
    var levelHandler: ((Float) -> Void)?
    /// 每次 `start()` 都會呼叫（nil＝這次沒有要提示的事）；收尾時以 nil 呼叫（spec §5.2）
    var onInputNote: ((String?) -> Void)?

    /// 診斷開關：環境變數 `SAYMEND_DEBUG_DROP_AUDIO=1`，或測試直接設定。開啟時所有收到的包都當成被丟掉，
    /// 模擬「開了但沒有聲音資料」讓 watchdog 真的觸發（spec §5.7 承認這條路在測試機上無法自然重現）。
    var dropAllForDiagnostics: Bool

    /// 最近一次收尾時，被接受的 frame 總數與觸發來源（給 BlackHole 實機測試比對用）
    private(set) var lastFinishedAcceptedFrames = 0
    private(set) var lastStopTrigger: String?

    private let settings: AppSettings
    private let catalog: AudioDeviceCatalog
    private let queue = DispatchQueue(label: "io.saymend.audio.capture")
    private var generation = 0
    private var active: ActiveCapture?

    /// 輸出格式固定 48 kHz／單聲道／Float32／非交錯（spec §5.3）。多聲道裝置由 AVFoundation 混成單聲道（spec §9 實測）。
    private static let outputSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: true,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 1,
    ]

    init(settings: AppSettings, catalog: AudioDeviceCatalog,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.settings = settings
        self.catalog = catalog
        dropAllForDiagnostics = environment["SAYMEND_DEBUG_DROP_AUDIO"] == "1"
        if dropAllForDiagnostics {
            AudioTimingLog.event("診斷模式：丟棄所有收音資料（SAYMEND_DEBUG_DROP_AUDIO=1）")
        }
    }

    func start() throws -> AsyncStream<AudioChunk> {
        dispatchPrecondition(condition: .onQueue(.main))
        return try MainActor.assumeIsolated { try startOnMain() }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        teardown(trigger: "stop")
    }

    // MARK: - 開麥（spec §5.6）

    @MainActor
    private func startOnMain() throws -> AsyncStream<AudioChunk> {
        let t0 = AudioTimingLog.now()
        if active != nil { teardown(trigger: "restart") }   // 上一段沒收尾就先收（spec §5.7）
        generation += 1
        let gen = generation

        // stream、continuation、bridge 在開麥**之前**就建好，之後 main 不再寫 bridge 的任何欄位：
        // startRunning() 返回後約 5 ms 首包就到了，之後才寫就是和 delegate queue 的 data race。
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        let bridge = SampleBridge(generation: gen, continuation: continuation,
                                  dropAll: dropAllForDiagnostics, owner: self)

        let selection = settings.audioInputSelection
        var captureDevices: [String: AVCaptureDevice] = [:]
        var attempts: [String] = []
        var lookupMs = 0, openMs = 0   // 開麥耗時拆解（spec §8.3）：查裝置 vs 開啟
        func timedLookup(_ find: () -> AVCaptureDevice?) -> AudioInputDevice? {
            let t = AudioTimingLog.now()
            let found = find()
            lookupMs += AudioTimingLog.ms(since: t)
            return remember(found)
        }
        func remember(_ device: AVCaptureDevice?) -> AudioInputDevice? {
            guard let device else { return nil }
            captureDevices[device.uniqueID] = device
            return AudioCaptureDevices.inputDevice(device)
        }

        let result: AudioCaptureStartResult<OpenedSession>
        do {
            result = try AudioCaptureStartPlan.run(
                selection: selection,
                authorization: AudioCaptureDevices.authorization(),
                marks: catalog.marks,
                // start() 裡不列舉裝置（冷啟動很貴，spec §5.6 第 2 步）：只依 UID 查與取系統預設
                lookup: { uid in timedLookup { AudioCaptureDevices.connectedDevice(uid: uid) } },
                systemDefault: { timedLookup { AudioCaptureDevices.systemDefault() } },
                open: { device in
                    guard let captureDevice = captureDevices[device.uid] else {
                        attempts.append("\(device.name):notFound")
                        return nil
                    }
                    let openStarted = AudioTimingLog.now()
                    defer { openMs += AudioTimingLog.ms(since: openStarted) }
                    switch openSession(captureDevice, bridge: bridge) {
                    case .opened(let session):
                        attempts.append("\(device.name):ok")
                        return session
                    case .failed(let reason):
                        attempts.append("\(device.name):\(reason)")
                        return nil
                    }
                })
        } catch {
            continuation.finish()   // 沒人用的串流也要關
            onInputNote?(nil)
            AudioTimingLog.start(device: "-", totalMs: AudioTimingLog.ms(since: t0),
                                 detail: "impl=capture error=\(error) attempts=\(attempts.joined(separator: ","))")
            throw error
        }

        if let failedUID = result.openFailedUID { catalog.markOpenFailed(failedUID) }
        if let selectedUID = selection.uid, result.device.uid == selectedUID { catalog.openSucceeded(selectedUID) }

        let capture = ActiveCapture(generation: gen, session: result.handle.session, output: result.handle.output,
                                    device: result.device, bridge: bridge,
                                    watchdog: CaptureWatchdog(startedAt: AudioTimingLog.now()), startedAt: t0)
        let center = NotificationCenter.default
        capture.tokens.append(center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                                 object: nil, queue: .main) { [weak self] note in
            let uid = (note.object as? AVCaptureDevice)?.uniqueID
            MainActor.assumeIsolated { self?.handleDisconnect(uid: uid, generation: gen) }
        })
        capture.tokens.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                                 object: result.handle.session, queue: .main) { [weak self] note in
            let message = (note.userInfo?[AVCaptureSessionErrorKey] as? NSError)?.localizedDescription ?? "?"
            MainActor.assumeIsolated { self?.handleRuntimeError(message, generation: gen) }
        })
        // DispatchSourceTimer 而不是 Timer：預設 run loop mode 的 Timer 在選單開著（event tracking）時不會觸發
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.watchdogTick(generation: gen) }
        }
        timer.resume()
        capture.timer = timer
        active = capture

        onInputNote?(result.note?.hudText)   // 無條件呼叫：沒有字樣時傳 nil，才不會留著上一次的
        AudioTimingLog.start(device: result.device.name, totalMs: AudioTimingLog.ms(since: t0),
                             detail: "impl=capture lookup=\(lookupMs)ms open=\(openMs)ms selection=\(selection.uid ?? "systemDefault") "
                                 + "attempts=\(attempts.joined(separator: ",")) note=\(result.note?.hudText ?? "-")")
        return stream
    }

    private enum OpenOutcome {
        case opened(OpenedSession)
        case failed(String)
    }

    /// 開啟一個裝置（spec §5.6 第 3 步）：input 不拋錯、`canAddInput`／`canAddOutput`、`startRunning()` 後 `isRunning`
    /// 都成立才算成功。不等首包（會拉長 main 卡住的時間）；「開了但沒資料」交給 watchdog。
    private func openSession(_ device: AVCaptureDevice, bridge: SampleBridge) -> OpenOutcome {
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            return .failed("input(\(error.localizedDescription))")
        }
        let session = AVCaptureSession()
        guard session.canAddInput(input) else { return .failed("canAddInput") }
        session.addInput(input)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = Self.outputSettings
        output.setSampleBufferDelegate(bridge, queue: queue)
        guard session.canAddOutput(output) else {
            discard(session, output)
            return .failed("canAddOutput")
        }
        session.addOutput(output)
        session.startRunning()
        guard session.isRunning else {
            discard(session, output)
            return .failed("notRunning")
        }
        return .opened(OpenedSession(session: session, output: output))
    }

    /// 開啟失敗的 session 清乾淨：備援的第二次開啟共用同一個 bridge，不能收到這個 session 的包
    private func discard(_ session: AVCaptureSession, _ output: AVCaptureAudioDataOutput) {
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
        queue.sync {}
    }

    // MARK: - 從 delegate queue 送回 main 的事件

    @MainActor
    fileprivate func firstBufferArrived(generation gen: Int, at time: TimeInterval) {
        guard let capture = active, capture.generation == gen else { return }
        AudioTimingLog.firstBuffer(device: capture.device.name, ms: Int(((time - capture.startedAt) * 1000).rounded()))
        // 只有系統預設會遇到：被標記的指定裝置之後不會再被開啟（spec §5.7）
        if catalog.marks.noData.contains(capture.device.uid) { catalog.receivedData(from: capture.device.uid) }
    }

    fileprivate func levelArrived(_ level: Float, generation gen: Int) {
        guard active?.generation == gen else { return }
        levelHandler?(level)
    }

    // MARK: - 收尾的觸發（spec §5.7）

    @MainActor
    private func watchdogTick(generation gen: Int) {
        guard let capture = active, capture.generation == gen else { return }
        let last = capture.bridge.lastAcceptedAt.withLock { $0 }
        let verdict = capture.watchdog.verdict(lastBufferAt: last, now: AudioTimingLog.now())
        guard verdict != .healthy else { return }
        AudioTimingLog.event("watchdog \(verdict) device=\(capture.device.name)")
        catalog.markNoData(capture.device.uid)
        teardown(trigger: "watchdog(\(verdict))")
    }

    @MainActor
    private func handleDisconnect(uid: String?, generation gen: Int) {
        guard let capture = active, capture.generation == gen, uid == capture.device.uid else { return }
        teardown(trigger: "disconnect")
    }

    @MainActor
    private func handleRuntimeError(_ message: String, generation gen: Int) {
        guard let capture = active, capture.generation == gen else { return }
        AudioTimingLog.event("runtimeError device=\(capture.device.name) error=\(message)")
        // 一個被接受的包都沒有就出錯：不標記的話，每次聽寫都會立刻空錄結束、也不會備援
        if capture.bridge.lastAcceptedAt.withLock({ $0 }) == nil { catalog.markNoData(capture.device.uid) }
        teardown(trigger: "runtimeError")
    }

    /// 內部收尾程序，只在 main 執行。四種觸發（stop／斷線／執行期錯誤／watchdog）與下一次 start() 都走這裡，
    /// 任意先後、重複發生都只收尾一次。收音元件**自己**跑完整套，不依賴 controller 之後呼叫 stop()。
    private func teardown(trigger: String) {
        guard let capture = active else { return }   // 冪等
        let t = AudioTimingLog.now()
        active = nil                                   // 先清掉，重入時直接 return
        capture.timer?.cancel()
        capture.tokens.forEach(NotificationCenter.default.removeObserver)
        capture.session.stopRunning()
        capture.output.setSampleBufferDelegate(nil, queue: nil)
        queue.sync {}                                  // 等已排隊的 callback 跑完
        let counts = queue.sync { capture.bridge.finishOnQueue() }   // 交出尾巴 → finish
        onInputNote?(nil)
        levelHandler?(0)
        lastFinishedAcceptedFrames = counts.acceptedFrames
        lastStopTrigger = trigger
        AudioTimingLog.stop(trigger: trigger, ms: AudioTimingLog.ms(since: t),
                            detail: "impl=capture device=\(capture.device.name) accepted=\(counts.acceptedFrames) "
                                + "droppedFormat=\(counts.droppedFormat) droppedConvert=\(counts.droppedConvert) "
                                + "droppedDiag=\(counts.droppedDiagnostics)")
    }
}

/// 通知與計時器的 callback 會捕捉 `self`。可以跨執行緒傳遞的理由：所有可變狀態只在 main 讀寫（callback 都註冊在
/// main queue、內部以 `MainActor.assumeIsolated` 接回），delegate queue 只碰 `SampleBridge` 自己的狀態與有鎖的欄位。
extension AudioCapture: @unchecked Sendable {}

private struct OpenedSession {
    let session: AVCaptureSession
    let output: AVCaptureAudioDataOutput
}

/// 一段收音的狀態，只在 main 讀寫。
private final class ActiveCapture {
    let generation: Int
    let session: AVCaptureSession
    let output: AVCaptureAudioDataOutput
    let device: AudioInputDevice
    let bridge: SampleBridge
    let watchdog: CaptureWatchdog
    /// `start()` 開始的時間（首包時間從這裡算，與現行做法的紀錄同一個起點）
    let startedAt: TimeInterval
    var tokens: [NSObjectProtocol] = []
    var timer: DispatchSourceTimer?

    init(generation: Int, session: AVCaptureSession, output: AVCaptureAudioDataOutput, device: AudioInputDevice,
         bridge: SampleBridge, watchdog: CaptureWatchdog, startedAt: TimeInterval) {
        self.generation = generation
        self.session = session
        self.output = output
        self.device = device
        self.bridge = bridge
        self.watchdog = watchdog
        self.startedAt = startedAt
    }
}

/// `AVCaptureAudioDataOutput` 的 delegate。建構時給齊的欄位之後不再從 main 寫入；其餘只在 delegate queue 上讀寫；
/// 唯一跨執行緒的是有鎖的 `lastAcceptedAt`。
private final class SampleBridge: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    struct Counts {
        let acceptedFrames: Int
        let droppedFormat: Int
        let droppedConvert: Int
        let droppedDiagnostics: Int
    }

    let generation: Int
    let continuation: AsyncStream<AudioChunk>.Continuation
    let dropAll: Bool
    private(set) weak var owner: AudioCapture?
    /// 最後一個**被接受且有資料**的包的時間（單調時鐘）。delegate queue 寫、main 上的 watchdog 讀
    let lastAcceptedAt = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)

    // 以下只在 delegate queue 上讀寫
    private var aggregator = AudioChunkAggregator()
    private var droppedConversions = 0
    private var droppedForDiagnostics = 0
    private var sawFirstBuffer = false
    private var finished = false

    init(generation: Int, continuation: AsyncStream<AudioChunk>.Continuation, dropAll: Bool, owner: AudioCapture) {
        self.generation = generation
        self.continuation = continuation
        self.dropAll = dropAll
        self.owner = owner
    }

    /// 順序很重要（spec §3.1 最怕「0 frame、沒有錯誤」）：只有真的被接受、而且有資料的包，才更新「最後一包時間」。
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard !finished else { return }
        guard let buffer = Self.pcmBuffer(from: sampleBuffer) else {
            droppedConversions += 1
            return
        }
        if dropAll {   // 診斷開關：和真的被丟掉的包走同一個位置
            droppedForDiagnostics += 1
            return
        }
        let result = aggregator.append(buffer)
        guard result.accepted else { return }   // 格式不符：aggregator 自己記數
        if buffer.frameLength > 0 {
            let now = AudioTimingLog.now()
            lastAcceptedAt.withLock { $0 = now }
            if !sawFirstBuffer {
                sawFirstBuffer = true
                let gen = generation
                DispatchQueue.main.async { [weak owner] in
                    MainActor.assumeIsolated { owner?.firstBufferArrived(generation: gen, at: now) }
                }
            }
        }
        for chunk in result.chunks {
            continuation.yield(chunk)
            if let level = AudioLevelMeter.level(of: chunk.buffer) {
                let gen = generation
                DispatchQueue.main.async { [weak owner] in owner?.levelArrived(level, generation: gen) }
            }
        }
    }

    /// 只在 delegate queue 上呼叫（收尾程序以 `queue.sync` 進來）：交出尾巴、結束串流，回傳計數。冪等。
    func finishOnQueue() -> Counts {
        if !finished {
            finished = true
            if let tail = aggregator.flush() { continuation.yield(tail) }
            continuation.finish()
        }
        return Counts(acceptedFrames: aggregator.acceptedFrames, droppedFormat: aggregator.droppedBuffers,
                      droppedConvert: droppedConversions, droppedDiagnostics: droppedForDiagnostics)
    }

    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames >= 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(frames, 1)))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        if frames > 0 {
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                      into: buffer.mutableAudioBufferList)
            guard status == noErr else { return nil }
        }
        return buffer
    }
}
