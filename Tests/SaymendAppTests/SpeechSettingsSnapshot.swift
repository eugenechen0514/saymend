import AppKit
import Foundation
import SwiftUI
import Testing
import SaymendCore
@testable import SaymendApp

/// 設定頁「朗讀」的畫面快照（預設跳過）：`SAYMEND_SNAPSHOT_DIR=<資料夾>` 才執行，三個 provider 各畫一張 PNG。
/// 不比對像素——用來在沒辦法實機點 UI 時檢查版面與文字有沒有擠壞。
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SAYMEND_SNAPSHOT_DIR"] != nil))
struct SpeechSettingsSnapshot {
    @Test func renderProviders() throws {
        let out = try #require(ProcessInfo.processInfo.environment["SAYMEND_SNAPSHOT_DIR"])
        _ = NSApplication.shared
        for kind in TTSProviderKind.allCases {
            let settings = AppSettings(defaults: UserDefaults(suiteName: "snap-\(UUID().uuidString)")!,
                                       secrets: InMemorySecretStore())
            settings.ttsProviderKind = kind
            settings.ttsMiniMaxAPIKey = "sk-test"
            try render(SpeechSettingsTab(settings: settings, speech: nil), size: CGSize(width: 560, height: 900),
                       to: out + "/speech-\(kind.rawValue).png")
        }
    }

    private func render<V: View>(_ view: V, size: CGSize, to path: String) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
