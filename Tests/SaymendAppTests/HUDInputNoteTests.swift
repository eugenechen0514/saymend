import Testing
import SaymendCore
@testable import SaymendApp

/// HUD 第二行的輸入裝置字樣（輸入裝置 spec §6.3）：只在收音中的四種狀態顯示。
@Suite struct HUDInputNoteTests {
    let note = "改用系統預設（找不到 AirPods Pro）"

    @Test func theNoteIsShownWhileRecording() {
        let recording: [HUDState] = [
            .listening(mode: .hold, volatile: "今天"), .selectionListening(mode: .locked, volatile: ""),
            .cliListening(volatile: "", loadingModel: false, origin: "mac-mini"), .noSpeechDetected(mode: .hold),
        ]
        for state in recording {
            #expect(HUDView.inputNoteLine(state: state, note: note) == note, "\(state)")
        }
    }

    @Test func theNoteIsHiddenOutsideRecording() {
        let others: [HUDState] = [.hidden, .lingering, .transcribing, .loadingModel, .notice("已修正"), .diff([])]
        for state in others {
            #expect(HUDView.inputNoteLine(state: state, note: note) == nil, "\(state)")
        }
    }

    @Test func thereIsNoSecondLineWithoutANote() {
        #expect(HUDView.inputNoteLine(state: .listening(mode: .hold, volatile: ""), note: nil) == nil)
        #expect(HUDView.inputNoteLine(state: .listening(mode: .hold, volatile: ""), note: "") == nil)
    }
}
