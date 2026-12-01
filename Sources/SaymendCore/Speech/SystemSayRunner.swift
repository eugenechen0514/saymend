import Darwin
import Foundation

/// 執行 macOS 的 `say`：文字走 stdin（開頭是「-」的文字才不會被當成選項），語音用 `-v`。
/// 取消時先 SIGTERM，`killGrace` 秒後還沒結束就 SIGKILL（同遠端橋接原本的處理）。
public struct SystemSayRunner: SystemSpeaking {
    public static let defaultPath = "/usr/bin/say"

    public let path: String
    public let killGrace: TimeInterval

    public init(path: String = SystemSayRunner.defaultPath, killGrace: TimeInterval = 3) {
        self.path = path
        self.killGrace = killGrace
    }

    public func say(_ text: String, voice: String?) async throws {
        try Task.checkCancellation()
        let run = SayProcess(path: path, voice: voice, text: text, killGrace: killGrace)
        let status = try await withTaskCancellationHandler {
            try await run.start()
        } onCancel: {
            run.cancel()
        }
        if Task.isCancelled || run.wasCancelled { throw CancellationError() }
        guard status.code == 0 else { throw SpeechError.sayFailed(status: status.code, message: status.stderr) }
    }
}

/// 一次 `say` 行程。取消可能早於行程啟動（onCancel 與 start 交錯），所以用旗標記住、啟動後立刻結束。
private final class SayProcess: @unchecked Sendable {
    struct Status { let code: Int32; let stderr: String }

    private let process = Process()
    private let text: String
    private let path: String
    private let killGrace: TimeInterval
    private let lock = NSLock()
    private var cancelled = false
    private var started = false

    init(path: String, voice: String?, text: String, killGrace: TimeInterval) {
        self.path = path
        self.text = text
        self.killGrace = killGrace
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = voice.map { ["-v", $0] } ?? []
    }

    var wasCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func start() async throws -> Status {
        let stdin = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Status, Error>) in
            let group = DispatchGroup()
            var errorText = ""
            group.enter()   // 行程結束
            group.enter()   // stderr 讀完
            process.terminationHandler = { _ in group.leave() }
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            do {
                try process.run()
                started = true
                lock.unlock()
            } catch {
                lock.unlock()
                continuation.resume(throwing: SpeechError.sayFailed(
                    status: -1, message: "無法執行 \(path)：\(error.localizedDescription)"))
                return
            }
            // say 先結束（被取消、語音不存在）時寫入要回 EPIPE，不能對整個 app 送 SIGPIPE
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let data = Data(text.utf8)
            DispatchQueue.global().async {
                try? stdin.fileHandleForWriting.write(contentsOf: data)
                try? stdin.fileHandleForWriting.close()
            }
            DispatchQueue.global().async {
                let bytes = stderr.fileHandleForReading.readDataToEndOfFile()
                errorText = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                group.leave()
            }
            group.notify(queue: .global()) { [process] in
                // 被 signal 結束的行程照 shell 慣例回報 128+N
                let code = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
                continuation.resume(returning: Status(code: code, stderr: errorText))
            }
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = started
        lock.unlock()
        guard running, process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + killGrace) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// `say -v '?'` 列出的一個系統語音。
public struct SystemVoice: Equatable, Sendable, Identifiable {
    /// 傳給 `say -v` 的名稱，例如 `Meijia (中文（台灣）)`
    public let name: String
    /// 例如 `zh_TW`
    public let locale: String

    public var id: String { name }

    public init(name: String, locale: String) {
        self.name = name
        self.locale = locale
    }
}

public enum SystemVoiceCatalog {
    /// 執行 `say -v '?'` 並解析。會阻塞，請在背景呼叫。
    public static func load(sayPath: String = SystemSayRunner.defaultPath) -> [SystemVoice] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sayPath)
        process.arguments = ["-v", "?"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// 一行一個：`名稱  語系  # 範例句`。名稱可能有空白與括號（`Eddy (中文（台灣）)`），所以從語系往回切。
    static func parse(_ output: String) -> [SystemVoice] {
        var voices: [SystemVoice] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let head = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let tokens = head.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard tokens.count >= 2, let localeToken = tokens.last, isLocale(localeToken) else { continue }
            guard let range = head.range(of: localeToken, options: .backwards) else { continue }
            let name = head[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            voices.append(SystemVoice(name: name, locale: String(localeToken)))
        }
        return voices
    }

    /// `en_US`、`zh_TW`、`ar_001`
    private static func isLocale(_ token: Substring) -> Bool {
        let parts = token.split(separator: "_")
        guard parts.count == 2 else { return false }
        return parts[0].count >= 2 && parts[0].count <= 3 && parts[0].allSatisfy(\.isLowercase)
            && parts[1].count >= 2 && parts[1].count <= 3 && parts[1].allSatisfy { $0.isUppercase || $0.isNumber }
    }
}
