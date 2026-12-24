import AppKit
import SwiftUI
import Testing
@testable import SaymendApp
@testable import SaymendCore

/// HUD 的文字不得折行：視窗貼齊的是單行的理想尺寸，一折行內容就會被擠出上下內距。
/// 會不會折行取決於文字寬度的小數誤差，只測一兩個狀態抓不到，所以掃過各狀態與暫時文字的字數。
@MainActor @Suite struct HUDLayoutTests {
    private static let speech = "我們下週二下午三點"

    /// 剛按下熱鍵（沒有暫時文字）與剛開口的頭幾個字，正是會折行的範圍
    @Test func hotkeyListeningStaysOnOneLine() async throws {
        for count in 0...Self.speech.count {
            let volatile = String(Self.speech.prefix(count))
            try await expectOneLine(.listening(mode: .hold, volatile: volatile))
            try await expectOneLine(.listening(mode: .locked, volatile: volatile))
            try await expectOneLine(.selectionListening(mode: .hold, volatile: volatile))
        }
    }

    @Test func otherStatesStayOnOneLine() async throws {
        let states: [HUDState] = [
            .noSpeechDetected(mode: .hold), .noSpeechDetected(mode: .locked), .lingering, .transcribing,
            .cliListening(volatile: "", loadingModel: false, origin: nil),
            .cliListening(volatile: "", loadingModel: true, origin: nil),
            .cliListening(volatile: "", loadingModel: false, origin: "mac-mini"),
            .notice("已修正"), .notice("說完這句再復原"), .notice("欄位已切換，內容已入剪貼簿"),
        ]
        for state in states { try await expectOneLine(state) }
    }

    /// 有第二行（輸入裝置字樣）時，兩行各自都不折行
    @Test func theInputNoteDoesNotWrapEitherLine() async throws {
        for device in ["AirPods Pro", "BlackHole 2ch", "eugene 16p麥克風", "MacBook Pro的麥克風", "A"] {
            try await expectOneLine(.listening(mode: .hold, volatile: ""), note: "改用系統預設（找不到 \(device)）")
        }
    }

    /// 比照 `HUDWindowController`：視窗貼齊回報的尺寸，再看上下內距裡有沒有畫到東西
    private func expectOneLine(_ state: HUDState, note: String? = nil,
                               sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let model = HUDModel()
        model.state = state
        model.inputNote = note
        var reported: CGSize?
        model.onContentSizeChange = { reported = $0 }
        let host = NSHostingView(rootView: HUDView(model: model))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 44),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for _ in 0..<200 where reported == nil { try await Task.sleep(for: .milliseconds(5)) }
        window.setContentSize(try #require(reported, sourceLocation: sourceLocation))
        host.layoutSubtreeIfNeeded()

        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds), sourceLocation: sourceLocation)
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        // 避開左右的圓角；內距是 8pt，取離邊 4pt 的橫線，那裡只該有底色。
        // 直接讀點陣資料：逐點 colorAt 會占住主執行緒太久，拖垮同時在等主佇列的測試
        let data = try #require(bitmap.bitmapData, sourceLocation: sourceLocation)
        let bytesPerPixel = bitmap.bitsPerPixel / 8
        let xs = Int(22 * scale)..<(bitmap.pixelsWide - Int(22 * scale))
        for y in [Int(4 * scale), bitmap.pixelsHigh - Int(4 * scale)] {
            let row = data + y * bitmap.bytesPerRow
            let background = row + xs.lowerBound * bytesPerPixel
            let isClean = xs.allSatisfy { x in
                (0..<bytesPerPixel).allSatisfy { abs(Int(row[x * bytesPerPixel + $0]) - Int(background[$0])) < 10 }
            }
            #expect(isClean, "折行：\(state)", sourceLocation: sourceLocation)
        }
    }
}
