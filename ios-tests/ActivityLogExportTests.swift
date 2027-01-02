import Foundation
import Testing
@testable import SideInstaller

@Suite("Activity log export")
struct ActivityLogExportTests {
    private func entry(_ message: String) -> LogStore.Entry {
        LogStore.Entry(stamp: "11:26:03.116", text: message)
    }

    @Test func shortLog() {
        #expect(ActivityLogExport(entries: []).excerpt.isEmpty)
        let log = ActivityLogExport(entries: [entry("你好 ✅"), entry("ok")])
        #expect(log.excerpt == "11:26:03.116  你好 ✅\n11:26:03.116  ok")
        #expect(log.data == Data(log.excerpt.utf8))
    }

    @Test func largeHistoryKeepsNewestInOrder() {
        let log = ActivityLogExport(entries: (0..<2000).map { entry("message \($0)") })
        let lines = log.excerpt.split(separator: "\n")
        #expect(lines.count == 21) // omission marker plus the last 20
        #expect(lines.first == "…")
        #expect(lines.dropFirst().first?.hasSuffix("message 1980") == true)
        #expect(lines.last?.hasSuffix("message 1999") == true)
        #expect(String(decoding: log.data, as: UTF8.self).split(separator: "\n").count == 2000)
    }

    @Test func hugeAndMultibyteEntries() {
        let huge = String(repeating: "签📱", count: 100_000)
        let log = ActivityLogExport(entries: Array(repeating: entry(huge), count: 13) + [entry("done")])
        let text = log.excerpt
        #expect(text.utf8.count <= 2048)
        #expect(text.hasPrefix("…\n"))
        #expect(text.contains("签📱"))
        #expect(!text.contains("�"))
        #expect(text.hasSuffix("done"))
        #expect(text.split(separator: "\n").allSatisfy { $0.utf8.count <= 512 })
    }

    @Test func formattingMarksAreRemovedFromPreview() {
        let log = ActivityLogExport(entries: [entry("1\u{202E}2\u{200B}3\u{FEFF}4")])
        #expect(log.excerpt == "11:26:03.116  1 2 3 4")
    }

    @Test func controlsInExcerptDoNotAlterTheFile() {
        let log = ActivityLogExport(entries: [entry("A\0B\r\nC\u{1B}D\tE")])
        #expect(log.excerpt == "11:26:03.116  A B C D E")
        #expect(String(decoding: log.data, as: UTF8.self) == "11:26:03.116  A\0B\r\nC\u{1B}D\tE")
    }
}
