import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Snapshot the already redacted entries. The file picker can serialize them
/// without reading the live store or sending the full log to the pasteboard.
struct ActivityLogExport: Transferable {
    let entries: [LogStore.Entry]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { log in log.data }
    }

    var data: Data {
        var result = Data()
        for (index, entry) in entries.enumerated() {
            if index > 0 { result.append(0x0A) }
            result.append(contentsOf: entry.stamp.utf8)
            result.append(contentsOf: "  ".utf8)
            result.append(contentsOf: entry.text.utf8)
        }
        return result
    }

    /// Bound work as well as output. Even one multiline DEBUG entry may be
    /// huge. Never build the whole string just to truncate it.
    var excerpt: String {
        let marker = "…\n"
        var remaining = 2048 - marker.utf8.count
        var newestFirst = [String]()
        for entry in entries.suffix(20).reversed() {
            let line = Self.preview(entry)
            let cost = line.utf8.count + (newestFirst.isEmpty ? 0 : 1)
            guard cost <= remaining else { break }
            remaining -= cost
            newestFirst.append(line)
        }
        let prefix = newestFirst.count < entries.count ? marker : ""
        return prefix + newestFirst.reversed().joined(separator: "\n")
    }

    private static func preview(_ entry: LogStore.Entry) -> String {
        var line = entry.stamp + "  "
        var remaining = 512 - line.utf8.count - "…".utf8.count
        var afterCR = false
        for scalar in entry.text.unicodeScalars {
            if afterCR && scalar == "\n" { afterCR = false; continue }
            afterCR = scalar == "\r"
            let printable: Unicode.Scalar
            switch scalar.value {
            case 0...31, 127...159, 0x061C, 0x200B, 0x200E, 0x200F,
                 0x2028...0x202E, 0x2066...0x2069, 0xFEFF:
                printable = " "
            default: printable = scalar
            }
            remaining -= printable.utf8.count
            guard remaining >= 0 else { return line + "…" }
            line.unicodeScalars.append(printable)
        }
        return line
    }

    @MainActor
    static func copyRecent() {
        let text = Self(entries: LogStore.shared.lines).excerpt
        guard !text.isEmpty else { return }
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
    }
}
