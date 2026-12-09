import AppKit

/// Selection is explicit; results have no notifications, sound, or logging.
/// Permission setup remains an explicit control-panel action.
@MainActor
final class CopyController {
    enum Outcome { case copied, cancelled, failed, superseded, ignored }
    private let pasteboard: NSPasteboard
    private let hasPermission: () -> Bool
    private let captureImage: (CGDirectDisplayID) async throws -> CGImage
    private let selectRegion: (CGImage, CGDirectDisplayID) async throws -> CGImage?
    private(set) var busy = false
    private(set) var lastCopiedChangeCount: Int?
    private(set) var status = "就绪。复制结果和错误只在此面板显示。"
    var onStatusChanged: ((String) -> Void)?

    init(pasteboard: NSPasteboard = .general,
         hasPermission: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
         captureImage: @escaping (CGDirectDisplayID) async throws -> CGImage = {
             try await CaptureService.capture(displayID: $0)
         },
         selectRegion: @escaping (CGImage, CGDirectDisplayID) async throws -> CGImage? = {
             try await RegionSelector.select(image: $0, displayID: $1)
         }) {
        self.pasteboard = pasteboard
        self.hasPermission = hasPermission
        self.captureImage = captureImage
        self.selectRegion = selectRegion
    }

    func setStatus(_ message: String) {
        status = message
        onStatusChanged?(message)
    }

    @discardableResult
    func copy(asText: Bool = false, displayID: CGDirectDisplayID, region: Bool = true) async -> Outcome {
        guard !busy else { return .ignored }
        guard hasPermission() else {
            setStatus("当前运行版本没有录屏权限。系统开关已开启时，请先退出重开；仍失败时，移除旧 Mori 授权记录并重新添加当前应用。")
            return .failed
        }
        busy = true
        defer { busy = false }
        let originalChangeCount = pasteboard.changeCount
        setStatus(asText ? "正在识别文字…" : "正在复制图片…")
        do {
            try Task.checkCancellation()
            var image = try await captureImage(displayID)
            try Task.checkCancellation()
            if region {
                setStatus("拖动框选区域，松开后自动复制；按 Esc 取消。")
                guard let selected = try await selectRegion(image, displayID) else {
                    setStatus("已取消截图，原剪贴板保持不变。")
                    return .cancelled
                }
                image = selected
            }
            try Task.checkCancellation()
            let capturedImage = image
            let text: String?
            if asText {
                text = try await Task.detached(priority: .userInitiated) {
                    try TextRecognizer.recognize(capturedImage)
                }.value
            } else {
                text = nil
            }
            try Task.checkCancellation()
            guard pasteboard.changeCount == originalChangeCount else {
                setStatus("检测到新的复制操作，本次结果未写入剪贴板。")
                return .superseded
            }
            if let text {
                try ClipboardWriter.write(text: text, to: pasteboard, expectedChangeCount: originalChangeCount)
                setStatus("文字已复制，按 ⌘V 直接粘贴，也可在 iPhone 上粘贴。")
            } else {
                try ClipboardWriter.write(image: image, to: pasteboard, expectedChangeCount: originalChangeCount)
                setStatus("图片已复制（\(image.width) × \(image.height)），按 ⌘V 粘贴到支持图片的应用，也可在 iPhone 上粘贴。")
            }
            lastCopiedChangeCount = pasteboard.changeCount
            return .copied
        } catch is CancellationError {
            setStatus("已取消截图，原剪贴板保持不变。")
            return .cancelled
        } catch MoriError.clipboardChanged {
            setStatus(MoriError.clipboardChanged.localizedDescription)
            return .superseded
        } catch {
            setStatus("复制失败：\(error.localizedDescription)")
            return .failed
        }
    }

    func clipboardDescription() -> String {
        guard lastCopiedChangeCount == pasteboard.changeCount else {
            return "当前剪贴板没有本次运行的最新结果，或内容已被其他复制操作替换。\n最近状态：\(status)"
        }
        if pasteboard.canReadObject(forClasses: [NSImage.self], options: nil) {
            return "图片仍在 Mac 剪贴板中。本机复制成功；iPhone 接收状态需要在手机上确认。"
        }
        if pasteboard.types?.contains(.string) == true {
            return "文字仍在 Mac 剪贴板中。本机复制成功；iPhone 接收状态需要在手机上确认。"
        }
        return "未检测到可粘贴的图片或文字，请重试。"
    }
}
