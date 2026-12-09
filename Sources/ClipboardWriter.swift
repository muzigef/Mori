import AppKit

enum MoriError: LocalizedError {
    case message(String)
    case clipboardChanged

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .clipboardChanged: return "检测到新的复制操作，本次结果未写入剪贴板。"
        }
    }
}

@MainActor
enum ClipboardWriter {
    static func write(text: String, to pasteboard: NSPasteboard, expectedChangeCount: Int? = nil) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MoriError.message("没有识别到文字，原剪贴板保持不变。可以尝试复制图片。")
        }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else {
            throw MoriError.message("无法准备文字。")
        }
        try commit(item, to: pasteboard, expectedChangeCount: expectedChangeCount)
    }

    static func write(image: CGImage, to pasteboard: NSPasteboard, expectedChangeCount: Int? = nil) throws {
        let representation = NSBitmapImageRep(cgImage: image)
        guard let png = representation.representation(using: .png, properties: [:]),
              let tiff = representation.tiffRepresentation else {
            throw MoriError.message("无法编码图片，原剪贴板保持不变。")
        }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png), item.setData(tiff, forType: .tiff) else {
            throw MoriError.message("无法准备图片。")
        }
        try commit(item, to: pasteboard, expectedChangeCount: expectedChangeCount)
    }

    private static func commit(_ item: NSPasteboardItem, to pasteboard: NSPasteboard, expectedChangeCount: Int?) throws {
        try Task.checkCancellation()
        // Check after PNG/TIFF encoding, immediately before clearing the board.
        // NSPasteboard has no atomic compare-and-swap across processes.
        if let expectedChangeCount, pasteboard.changeCount != expectedChangeCount {
            throw MoriError.clipboardChanged
        }
        // An ordinary general pasteboard participates in Universal Clipboard.
        // Do not set .currentHostOnly or clear/restore contents after copying.
        pasteboard.prepareForNewContents(with: [])
        guard pasteboard.writeObjects([item]) else {
            throw MoriError.message("剪贴板写入失败，请重试。")
        }
    }
}
