import Foundation

/// `saymend` 的指令。
public enum CLICommand: Equatable, Sendable {
    case status(json: Bool)
    case dictate(DictateOptions, json: Bool)
    case stop(json: Bool)
    case cancel(json: Bool)
    /// `presence`：`--presence <tag>`，這條 events 連線開著的期間宣告這個 tag
    case events(presence: String?, json: Bool)
    case version(json: Bool)
    /// `text`：命令列上的文字（nil＝從 stdin 讀，與 macOS 的 `say` 相同）
    case say(voice: String?, text: String?, json: Bool)
    case help

    public var json: Bool {
        switch self {
        case .status(let j), .dictate(_, let j), .stop(let j), .cancel(let j), .events(_, let j), .version(let j),
             .say(_, _, let j): return j
        case .help: return false
        }
    }
}

/// 用法錯誤（exit 2）。`json`：命令列上有沒有 `--json`——有的話錯誤也要以 NDJSON error 物件輸出。
public struct CLIUsageError: Error, Equatable {
    public let message: String
    public let json: Bool
}

public enum CLIArguments {
    public static let usage = """
        用法：saymend <指令> [選項]

        指令：
          status [--json]                 app 狀態（state／source／modelReady／presence）
          dictate [--json] [--max-seconds N] [--silence-ms N] [--no-speech-seconds N] [--polish]
                                          開始一段 CLI 來源的聽寫，阻塞到結束；結果只回給呼叫端、不上屏
          stop [--json]                   結束目前 CLI 聽寫並定稿
          cancel [--json]                 丟棄目前 CLI 聽寫
          events [--json] [--presence <tag>]
                                          長駐串流所有來源的狀態變化（含 presence 各 tag 的連線數）；
                                          --presence：連線開著的期間宣告這個 tag，tag 為 [a-z0-9_-]{1,32}
          say [--json] [-v 語音] [文字…]   用「設定 › 朗讀」選的 provider 唸出文字，阻塞到唸完；
                                          沒給文字就讀 stdin（同 macOS 的 say）。-v 是 macOS 的語音名稱，
                                          只用在系統語音（雲端 provider 失敗而改用系統語音時也用它）
          --version [--json]              CLI／app／協定版本

        exit code：0 成功、1 一般錯誤、2 用法錯誤、3 app 未執行、4 忙碌／無可停的聽寫、
                   5 已取消、6 沒偵測到說話／結果為空、7 模型未就緒或逾時、8 權限不足
        """

    public static func parse(_ args: [String]) throws -> CLICommand {
        let json = args.contains("--json")
        func fail(_ message: String) -> CLIUsageError { CLIUsageError(message: message, json: json) }

        guard let first = args.first else { throw fail("缺少指令") }
        if first == "-h" || first == "--help" || first == "help" { return .help }
        if first == "--version" || first == "version" {
            try rejectUnknown(args.dropFirst(), allowed: ["--json"], fail: fail)
            return .version(json: json)
        }
        let rest = Array(args.dropFirst())
        switch first {
        case "status":
            try rejectUnknown(rest[...], allowed: ["--json"], fail: fail)
            return .status(json: json)
        case "stop":
            try rejectUnknown(rest[...], allowed: ["--json"], fail: fail)
            return .stop(json: json)
        case "cancel":
            try rejectUnknown(rest[...], allowed: ["--json"], fail: fail)
            return .cancel(json: json)
        case "events":
            return .events(presence: try parseEvents(rest, fail: fail), json: json)
        case "dictate":
            return .dictate(try parseDictate(rest, fail: fail), json: json)
        case "say":
            let (voice, text) = try parseSay(rest, fail: fail)
            return .say(voice: voice, text: text, json: json)
        default:
            throw fail("未知指令：\(first)")
        }
    }

    private static func rejectUnknown(_ args: ArraySlice<String>, allowed: Set<String>,
                                      fail: (String) -> CLIUsageError) throws {
        for a in args where !allowed.contains(a) { throw fail("未知選項：\(a)") }
    }

    /// `--presence <tag>` 與 `--presence=<tag>` 都收。回傳宣告的 tag（沒帶＝nil）。
    private static func parseEvents(_ args: [String], fail: (String) -> CLIUsageError) throws -> String? {
        var presence: String?
        var i = 0
        while i < args.count {
            let raw = args[i]
            if raw == "--json" {
                i += 1
                continue
            }
            let tag: String
            if raw == "--presence" {
                i += 1
                // 下一個參數是選項（例如 `--presence --json`）＝漏了 tag。tag 的字元集含 `-`，不擋的話 `--json` 會被當成 tag。
                guard i < args.count, !args[i].hasPrefix("--") else { throw fail("--presence 缺少 tag") }
                tag = args[i]
            } else if raw.hasPrefix("--presence=") {
                tag = String(raw.dropFirst("--presence=".count))
            } else {
                throw fail("未知選項：\(raw)")
            }
            guard presence == nil else { throw fail("--presence 只能指定一次") }
            guard ControlPresence.isValidTag(tag) else { throw fail("--presence 的 tag 必須符合 [a-z0-9_-]{1,32}：\(tag)") }
            presence = tag
            i += 1
        }
        return presence
    }

    /// `-v 語音`、`--voice 語音`、`--voice=語音`；`--` 之後全部是文字。其他以 `-` 開頭的參數一律拒絕
    /// （macOS `say` 的 `-f`／`-o`／`-r` 等都不支援）。文字參數以空白連接；沒有文字參數回 nil。
    private static func parseSay(_ args: [String], fail: (String) -> CLIUsageError) throws -> (String?, String?) {
        var voice: String?
        var words: [String] = []
        var i = 0
        var optionsEnded = false
        while i < args.count {
            let raw = args[i]
            i += 1
            if optionsEnded || !raw.hasPrefix("-") || raw == "-" {
                words.append(raw)
                continue
            }
            if raw == "--" {
                optionsEnded = true
                continue
            }
            if raw == "--json" { continue }
            let value: String
            if raw == "-v" || raw == "--voice" {
                guard i < args.count else { throw fail("\(raw) 缺少語音名稱") }
                value = args[i]
                i += 1
            } else if raw.hasPrefix("--voice=") {
                value = String(raw.dropFirst("--voice=".count))
            } else {
                throw fail("未知選項：\(raw)（say 只支援 -v）")
            }
            guard voice == nil else { throw fail("語音只能指定一次") }
            guard ControlSpeech.isValidVoice(value) else { throw fail("語音名稱不合法：\(value)") }
            voice = value
        }
        return (voice, words.isEmpty ? nil : words.joined(separator: " "))
    }

    /// 數值選項同時接受 `--flag N` 與 `--flag=N`。
    private static func parseDictate(_ args: [String], fail: (String) -> CLIUsageError) throws -> DictateOptions {
        var o = DictateOptions()
        var i = 0
        func value(_ flag: String, inline: String?) throws -> String {
            if let inline { return inline }
            i += 1
            guard i < args.count else { throw fail("\(flag) 缺少數值") }
            return args[i]
        }
        while i < args.count {
            let raw = args[i]
            let (flag, inline): (String, String?) = {
                guard raw.hasPrefix("--"), let eq = raw.firstIndex(of: "=") else { return (raw, nil) }
                return (String(raw[..<eq]), String(raw[raw.index(after: eq)...]))
            }()
            switch flag {
            case "--json":
                guard inline == nil else { throw fail("--json 不接受數值") }
            case "--polish":
                guard inline == nil else { throw fail("--polish 不接受數值") }
                o.polish = true
            case "--max-seconds":
                let v = try value(flag, inline: inline)
                guard let d = Double(v) else { throw fail("--max-seconds 不是數字：\(v)") }
                o.maxSeconds = d
            case "--silence-ms":
                let v = try value(flag, inline: inline)
                guard let n = Int(v) else { throw fail("--silence-ms 不是整數：\(v)") }
                o.silenceMs = n
            case "--no-speech-seconds":
                let v = try value(flag, inline: inline)
                guard let d = Double(v) else { throw fail("--no-speech-seconds 不是數字：\(v)") }
                o.noSpeechSeconds = d
            default:
                throw fail("未知選項：\(raw)")
            }
            i += 1
        }
        if let problem = o.validationError() { throw fail(problem) }
        return o
    }
}

/// CLI 自己的版本：從它所在的 app bundle 讀（`Saymend.app/Contents/Helpers/saymend` → `Contents/Info.plist`）。
/// 版本號只在 Info.plist 維護一份，CLI 與 app 不會各寫各的而飄掉。不在 bundle 裡（`swift run`）回 nil。
public enum CLIVersion {
    public static func detect(executable: URL) -> String? {
        let resolved = executable.resolvingSymlinksInPath()
        let contents = resolved.deletingLastPathComponent().deletingLastPathComponent()
        let plist = contents.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = dict["CFBundleShortVersionString"] as? String else { return nil }
        return version
    }
}
