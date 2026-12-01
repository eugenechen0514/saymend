import Foundation

/// 把要朗讀的文字切成幾段，讓雲端 provider 一段一段合成：第一段短（第一句快點出聲），之後的段落長一點。
/// **所有段落依序接起來就是原文**（一個字都不丟、不改），退回系統語音時才接得回剩下的文字。
public enum SpeechTextSplitter {
    public static let defaultFirstLimit = 120
    public static let defaultLimit = 600

    /// 句尾：遇到就斷句（英文句點另外判斷，後面要接空白或結尾才算）
    static let terminators: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "\n", "…"]
    /// 句尾之後還屬於同一句的收尾符號
    static let closers: Set<Character> = ["」", "』", "）", ")", "】", "]", "\"", "'", "”", "’", "》"]
    /// 一句太長、要硬切時，優先切在這些字之後
    static let softBreaks: Set<Character> = ["，", ",", "、", "：", ":", " ", "　"]

    public static func split(_ text: String, firstLimit: Int = defaultFirstLimit, limit: Int = defaultLimit) -> [String] {
        let firstLimit = max(1, firstLimit)
        let limit = max(firstLimit, limit)
        var segments: [String] = []
        var current = ""
        func cap() -> Int { segments.isEmpty ? firstLimit : limit }
        func flush() {
            guard !current.isEmpty else { return }
            segments.append(current)
            current = ""
        }

        for sentence in sentences(text) {
            if isBlank(sentence) {
                // 空白不花合成的力氣：跟著目前這段（或上一段）走，不自成一段
                if current.isEmpty, !segments.isEmpty { segments[segments.count - 1] += sentence } else { current += sentence }
                continue
            }
            if current.count + sentence.count <= cap() {
                current += sentence
                continue
            }
            flush()
            var rest = Substring(sentence)
            while rest.count > cap() {
                let cut = hardCut(rest, limit: cap())
                current = String(rest[..<cut])
                flush()
                rest = rest[cut...]
            }
            current = String(rest)
        }
        flush()
        return segments
    }

    /// 依句尾切成句子；每句包含它的句尾、收尾符號與後面的空白。
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var buffer = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            buffer.append(c)
            i += 1
            let isEnd: Bool
            if c == "." {
                isEnd = i == chars.count || chars[i].isWhitespace
            } else {
                isEnd = terminators.contains(c)
            }
            guard isEnd else { continue }
            // 連續的句尾（「？！」「...」）、收尾符號與後面的空白都算這一句
            while i < chars.count, terminators.contains(chars[i]) || closers.contains(chars[i]) || chars[i] == "." {
                buffer.append(chars[i])
                i += 1
            }
            while i < chars.count, chars[i].isWhitespace {
                buffer.append(chars[i])
                i += 1
            }
            result.append(buffer)
            buffer = ""
        }
        if !buffer.isEmpty { result.append(buffer) }
        return result
    }

    /// 在前 `limit` 個字裡找切點：後半段裡最後一個軟斷點之後；找不到就切在第 `limit` 個字。
    static func hardCut(_ text: Substring, limit: Int) -> Substring.Index {
        let end = text.index(text.startIndex, offsetBy: limit)
        let half = text.index(text.startIndex, offsetBy: limit / 2)
        var i = end
        while i > half {
            let previous = text.index(before: i)
            if softBreaks.contains(text[previous]) { return i }
            i = previous
        }
        return end
    }

    static func isBlank(_ s: String) -> Bool {
        s.allSatisfy { $0.isWhitespace }
    }
}
