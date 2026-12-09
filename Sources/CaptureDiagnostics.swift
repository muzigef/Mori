import AppKit
import Security

/// Explicit diagnostics only: records metadata, never screenshots or OCR text.
@MainActor
enum CaptureDiagnostics {
    struct Report: Codable {
        var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        var applicationPath = Bundle.main.bundlePath
        var processID = ProcessInfo.processInfo.processIdentifier
        var permissionGranted = CGPreflightScreenCaptureAccess()
        var signingRequirement = requirement()
        var stage = "starting"
        var width: Int?
        var height: Int?
        var pngReadable = false
        var tiffReadable = false
        var error: String?
    }

    nonisolated static func requirement() -> String {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var description: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &description) == errSecSuccess,
              let description else { return "unavailable" }
        return description as String
    }

    static func save(_ report: Report, to outputURL: URL) throws {
        let data = try JSONEncoder().encode(report)
        try data.write(to: outputURL, options: [.atomic])
    }

    @discardableResult
    static func run(outputURL: URL, selectRegion: Bool) async throws -> Bool {
        var report = Report()
        // Fail before accessing the screen if the report destination is unusable.
        try save(report, to: outputURL)
        guard report.permissionGranted else {
            report.stage = "permission-denied"
            report.error = "当前应用进程尚未获得录屏授权。"
            try save(report, to: outputURL)
            return false
        }
        report.stage = "capturing"
        try save(report, to: outputURL)
        do {
            let displayID = CaptureService.displayUnderPointer()
            var image = try await CaptureService.capture(displayID: displayID)
            if selectRegion {
                report.stage = "selecting"
                try save(report, to: outputURL)
                guard let selected = try await RegionSelector.select(image: image, displayID: displayID) else {
                    report.stage = "cancelled"
                    try save(report, to: outputURL)
                    return false
                }
                image = selected
            }
            // Exercise the exact image writer without replacing the user's clipboard.
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            try ClipboardWriter.write(image: image, to: pasteboard)
            report.width = image.width
            report.height = image.height
            report.pngReadable = pasteboard.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) } != nil
            report.tiffReadable = pasteboard.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0) } != nil
            report.stage = report.pngReadable && report.tiffReadable ? "passed" : "clipboard-failed"
        } catch {
            report.stage = "capture-failed"
            report.error = error.localizedDescription
        }
        try save(report, to: outputURL)
        return report.stage == "passed"
    }
}
