import Testing
@testable import SaymendCore

/// 兩個裝置都被標記的起點：每個解除方式都要只解除「那一個」裝置。
private func markedAB() -> AudioInputMarks {
    var m = AudioInputMarks()
    m.markNoData("A")
    m.markNoData("B")
    m.markOpenFailed("A")
    return m
}

@Test func freshMarksAreEmpty() {
    let m = AudioInputMarks()
    #expect(m.noData.isEmpty)
    #expect(m.lastOpenFailed == nil)
}

@Test func deviceConnectedClearsOnlyThatDevice() {
    var m = markedAB()
    m.deviceConnected("A")
    #expect(m.noData == ["B"])
    #expect(m.lastOpenFailed == nil)
}

@Test func userSelectedClearsOnlyThatDevice() {
    var m = markedAB()
    m.userSelected("A")
    #expect(m.noData == ["B"])
    #expect(m.lastOpenFailed == nil)
}

@Test func userSelectingAnotherDeviceKeepsTheOpenFailedMark() {
    var m = markedAB()
    m.userSelected("B")
    #expect(m.noData == ["A"])
    #expect(m.lastOpenFailed == "A")
}

@Test func receivedDataClearsOnlyTheNoDataMarkOfThatDevice() {
    var m = markedAB()
    m.receivedData(from: "A")
    #expect(m.noData == ["B"])
    #expect(m.lastOpenFailed == "A", "收到資料只解除「沒有聲音資料」，不管開啟失敗")
}

@Test func openSucceededClearsOnlyAMatchingOpenFailedMark() {
    var m = markedAB()
    m.openSucceeded("B")
    #expect(m.lastOpenFailed == "A")
    m.openSucceeded("A")
    #expect(m.lastOpenFailed == nil)
    #expect(m.noData == ["A", "B"], "開啟成功不代表有資料，不動 noData")
}

@Test func markOpenFailedKeepsOnlyTheMostRecentDevice() {
    var m = AudioInputMarks()
    m.markOpenFailed("A")
    m.markOpenFailed("B")
    #expect(m.lastOpenFailed == "B")
}

@Test func marksAreIdempotent() {
    var m = AudioInputMarks()
    m.markNoData("A")
    m.markNoData("A")
    #expect(m.noData == ["A"])
    m.deviceConnected("A")
    m.deviceConnected("A")
    m.userSelected("Z")
    m.receivedData(from: "Z")
    m.openSucceeded("Z")
    #expect(m == AudioInputMarks())
}
