import AppKit
import ScreenCaptureKit
import Vision

@MainActor
enum CaptureService {
    static func displayUnderPointer() -> CGDirectDisplayID {
        let position = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(position) } ?? NSScreen.main
        return (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value ?? CGMainDisplayID()
    }

    static func capture(displayID: CGDirectDisplayID) async throws -> CGImage {
        guard CGPreflightScreenCaptureAccess() else {
            throw MoriError.message("尚未获得屏幕录制授权。按 ⌃⌥⌘, 打开面板完成授权。")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard !content.displays.isEmpty else {
            throw MoriError.message("当前没有可截取的显示器。请解锁 Mac，并确认目标屏幕已连接后重试。")
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw MoriError.message("所选屏幕已断开，请移动鼠标到目标屏幕后重试。")
        }
        // This affects only Mori's own capture. It cannot change another app's
        // recording filter. Use process identity rather than window titles.
        let ownApplications = content.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier
        }
        let filter = SCContentFilter(display: display,
                                     excludingApplications: ownApplications,
                                     exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(filter.contentRect.width * CGFloat(filter.pointPixelScale)))
        configuration.height = max(1, Int(filter.contentRect.height * CGFloat(filter.pointPixelScale)))
        configuration.showsCursor = false
        configuration.capturesAudio = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

enum TextRecognizer {
    static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        // Avoid rewriting identifiers as dictionary words when copying code.
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
