import Darwin
import Foundation
import Testing
@testable import SaymendControl

/// `saymend say`：線上協定、參數解析與 CLI 輸出（docs/control-interface.md）
@Suite struct SayProtocolTests {
    @Test func sayRequestRoundTrips() throws {
        for r: ControlRequest in [.say(text: "你好", voice: nil), .say(text: "-f 像選項的文字", voice: "Meijia")] {
            #expect(try ControlRequest.decode(r.encoded()) == r)
        }
        #expect(ControlRequest.say(text: "hi", voice: nil).encoded() == #"{"v":1,"cmd":"say","text":"hi","voice":null}"#)
    }

    @Test func sayRequestIsValidatedAndTruncated() throws {
        #expect(throws: ControlRequest.DecodeError.malformed("語音名稱不合法")) {
            try ControlRequest.decode(#"{"v":1,"cmd":"say","text":"hi","voice":"-o /tmp/x"}"#)
        }
        #expect(throws: ControlRequest.DecodeError.malformed("text 必須是字串")) {
            try ControlRequest.decode(#"{"v":1,"cmd":"say","text":1}"#)
        }
        #expect(throws: ControlRequest.DecodeError.malformed("voice 不是字串")) {
            try ControlRequest.decode(#"{"v":1,"cmd":"say","text":"hi","voice":3}"#)
        }
        let long = String(repeating: "a", count: ControlSpeech.maxCharacters + 10)
        let decoded = try ControlRequest.decode(#"{"v":1,"cmd":"say","text":"\#(long)"}"#)
        #expect(decoded == .say(text: String(repeating: "a", count: ControlSpeech.maxCharacters), voice: nil))
    }

    @Test func spokenMessageRoundTripsAndEndsTheConnection() throws {
        for m: ControlMessage in [.spoken(provider: "minimax", fallback: nil),
                                  .spoken(provider: "openAICompat", fallback: "OpenAI compatible：逾時")] {
            #expect(try ControlMessage.decode(m.encoded()) == m)
            #expect(m.isTerminal)
        }
        #expect(ControlMessage.spoken(provider: "system", fallback: nil).encoded()
                == #"{"v":1,"type":"spoken","provider":"system","fallback":null}"#)
    }

    @Test func voiceRuleMatchesTheRemoteBridge() {
        #expect(ControlSpeech.isValidVoice("Meijia"))
        #expect(ControlSpeech.isValidVoice("Eddy (English (US))"))
        #expect(!ControlSpeech.isValidVoice("-v"))
        #expect(!ControlSpeech.isValidVoice(""))
        #expect(!ControlSpeech.isValidVoice("a;rm -rf"))
        #expect(!ControlSpeech.isValidVoice(String(repeating: "a", count: 65)))
    }
}

@Suite struct SayArgumentsTests {
    @Test func parsesVoiceFormsAndText() throws {
        #expect(try CLIArguments.parse(["say"]) == .say(voice: nil, text: nil, json: false))
        #expect(try CLIArguments.parse(["say", "-v", "Meijia"]) == .say(voice: "Meijia", text: nil, json: false))
        #expect(try CLIArguments.parse(["say", "--voice", "Flo", "--json"]) == .say(voice: "Flo", text: nil, json: true))
        #expect(try CLIArguments.parse(["say", "--voice=Flo", "你好", "世界"]) == .say(voice: "Flo", text: "你好 世界", json: false))
        #expect(try CLIArguments.parse(["say", "--", "-5", "度"]) == .say(voice: nil, text: "-5 度", json: false))
    }

    @Test func rejectsWhatSayDoesNotSupport() {
        for args in [["say", "-f", "x.txt"], ["say", "-v"], ["say", "-v", "-o"], ["say", "-v", "A", "-v", "B"], ["say", "-r", "200"]] {
            #expect(throws: CLIUsageError.self, "\(args)") { try CLIArguments.parse(args) }
        }
    }
}

/// CLI 端到端：真的 socket 接上腳本化的 app 端
@MainActor
@Suite(.serialized) struct SayRunnerTests {
    private func withServer(_ reply: @escaping (ControlRequest) -> [ControlMessage]?,
                            _ body: (String, ScriptedHandler) async throws -> Void) async throws {
        let (dir, path) = makeSocketPath()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let handler = ScriptedHandler()
        handler.reply = reply
        let server = ControlServer(socketPath: path, handler: handler)
        try server.start()
        defer { server.stop() }
        try await body(path, handler)
    }

    private func run(_ path: String, _ args: [String], stdin: String = "") async -> (Int32, CapturedOutput) {
        let captured = CapturedOutput()
        let runner = CLIRunner(socketPath: path, output: captured.output, cliVersion: "1.2.3",
                               terminate: { _ in }, readInput: { stdin })
        let code = await background { runner.run(args) }
        return (code, captured)
    }

    @Test func textComesFromStdinWhenNotGivenAndTheResultIsSilentOnSuccess() async throws {
        try await withServer({ _ in [.spoken(provider: "minimax", fallback: nil)] }) { path, handler in
            let (code, o) = await run(path, ["say", "-v", "Meijia"], stdin: "第一行\n第二行")
            #expect(code == 0)
            #expect(o.out.isEmpty)
            #expect(o.err.isEmpty)
            #expect(handler.requests == [.say(text: "第一行\n第二行", voice: "Meijia")])
            let (_, j) = await run(path, ["say", "--json", "hello"])
            #expect(j.out == [#"{"v":1,"type":"spoken","provider":"minimax","fallback":null}"#])
            #expect(handler.requests.last == .say(text: "hello", voice: nil))
        }
    }

    @Test func fallbackIsReportedOnStderrButStillSucceeds() async throws {
        try await withServer({ _ in [.spoken(provider: "minimax", fallback: "MiniMax：餘額不足（1008）")] }) { path, _ in
            let (code, o) = await run(path, ["say", "hi"])
            #expect(code == 0)
            #expect(o.err == ["saymend: MiniMax：餘額不足（1008），改用系統語音"])
        }
    }

    @Test func errorsKeepTheContractExitCodes() async throws {
        try await withServer({ _ in [.error(code: .general, message: "朗讀失敗：say 失敗")] }) { path, _ in
            let (code, o) = await run(path, ["say", "--json", "hi"])
            #expect(code == 1)
            #expect(o.out == [#"{"v":1,"type":"error","code":"error","message":"朗讀失敗：say 失敗"}"#])
        }
        let (dir, path) = makeSocketPath()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let (code, o) = await run(path, ["say", "hi"])
        #expect(code == 3, "app 沒在跑")
        #expect(o.err == ["saymend: Saymend.app 未執行"])
    }

    @Test func appRejectingAnUnknownCommandIsAUsageError() async throws {
        // 模擬舊版 app：直接把 say 當成未知指令（ControlServer 解碼失敗時回的就是這個）
        try await withServer({ _ in [.error(code: .usage, message: "請求格式錯誤：未知指令：say")] }) { path, _ in
            let (code, _) = await run(path, ["say", "hi"])
            #expect(code == 2)
        }
    }

    @Test func killingTheCLIClosesTheConnection() async throws {
        try await withServer({ _ in nil }) { path, handler in
            let captured = CapturedOutput()
            let exited = ExitRecorder()
            let runner = CLIRunner(socketPath: path, output: captured.output, cliVersion: "1",
                                   terminate: { exited.record($0) }, readInput: { "很長的一段話" })
            async let finished = background { runner.run(["say"]) }
            #expect(await waitUntil { handler.requests.count == 1 })
            runner.interrupt()
            #expect(exited.codes == [5], "say 被中斷照慣例 exit 5（行程結束＝連線關閉，app 停止朗讀）")
            // 真的 CLI 在 terminate 時就結束了；測試裡讓 app 端收尾，run 才會回來
            handler.peers[0].close()
            _ = await finished
        }
    }
}

final class ExitRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _codes: [Int32] = []
    var codes: [Int32] { lock.lock(); defer { lock.unlock() }; return _codes }
    func record(_ c: Int32) { lock.lock(); _codes.append(c); lock.unlock() }
}
