import AppKit

@main
struct CoreSmokeTests {
    @MainActor
    static func main() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let original = "题目：两数之和\nvector<int> nums = {2, 7};\n答案图片 📱"
        try ClipboardWriter.write(text: original, to: pasteboard)
        precondition(pasteboard.string(forType: .string) == original, "Unicode text roundtrip failed")
        let count = pasteboard.changeCount
        do {
            try ClipboardWriter.write(text: " \n\t", to: pasteboard)
            fatalError("Empty OCR must not overwrite clipboard")
        } catch {
            precondition(pasteboard.changeCount == count, "Empty OCR changed clipboard")
            precondition(pasteboard.string(forType: .string) == original)
        }
        print("PASS: Unicode clipboard roundtrip and empty OCR preservation")

        let image = makeFixture()
        try ClipboardWriter.write(image: image, to: pasteboard)
        guard let png = pasteboard.data(forType: .png),
              let tiff = pasteboard.data(forType: .tiff),
              let decodedPNG = NSBitmapImageRep(data: png),
              let decodedTIFF = NSBitmapImageRep(data: tiff) else {
            fatalError("PNG/TIFF pasteboard representations missing or invalid")
        }
        precondition(decodedPNG.pixelsWide == image.width && decodedPNG.pixelsHigh == image.height)
        precondition(decodedTIFF.pixelsWide == image.width && decodedTIFF.pixelsHigh == image.height)
        precondition(pasteboard.canReadObject(forClasses: [NSImage.self], options: nil))
        print("PASS: PNG and TIFF image dimensions and standard image pasteboard compatibility")

        let text = try TextRecognizer.recognize(image)
        precondition(text.contains("Mori OCR 12345"), "OCR fixture was not recognized: \(text)")
        precondition(text.contains("两数之和"), "Chinese OCR fixture was not recognized: \(text)")
        print("PASS: local English and Chinese Vision OCR on generated fixture")
        try await checkController(pasteboard: pasteboard, image: image)
        checkSelectionGeometry()
        try await checkRegionCopy(pasteboard: pasteboard, image: image)
        try await checkCancellation(pasteboard: pasteboard, image: image)
        try checkCommitGuard(pasteboard: pasteboard, image: image)
        try checkLaunchAndDiagnostics()
        print("NOT TESTED: actual display capture, global key delivery, iPhone sync, third-party recording")
    }

    @MainActor
    static func checkCancellation(pasteboard: NSPasteboard, image: CGImage) async throws {
        try ClipboardWriter.write(text: "keep when task is cancelled", to: pasteboard)
        let before = pasteboard.changeCount
        var continuation: CheckedContinuation<CGImage, Never>?
        var captures = 0
        let controller = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in
            captures += 1
            if captures > 1 { return image }
            return await withCheckedContinuation { continuation = $0 }
        })
        let first = Task { @MainActor in await controller.copy(displayID: 1, region: false) }
        for _ in 0..<1000 {
            if continuation != nil { break }
            await Task.yield()
        }
        guard let continuation else { fatalError("Capture did not start") }
        let duplicate = await controller.copy(displayID: 1, region: false)
        precondition(duplicate == .ignored && captures == 1)
        first.cancel()
        continuation.resume(returning: image)
        let outcome = await first.value
        precondition(outcome == .cancelled && !controller.busy)
        precondition(pasteboard.changeCount == before && controller.lastCopiedChangeCount == nil)
        let retry = await controller.copy(displayID: 1, region: false)
        precondition(retry == .copied && captures == 2)
        print("PASS: duplicate capture is ignored, cancelled tasks preserve clipboard, and retry succeeds")
    }

    @MainActor
    static func checkCommitGuard(pasteboard: NSPasteboard, image: CGImage) throws {
        let stale = pasteboard.changeCount
        try ClipboardWriter.write(text: "new external copy", to: pasteboard)
        let current = pasteboard.changeCount
        do {
            try ClipboardWriter.write(image: image, to: pasteboard, expectedChangeCount: stale)
            fatalError("Stale encoded image overwrote newer clipboard")
        } catch MoriError.clipboardChanged {}
        do {
            try ClipboardWriter.write(text: "stale OCR", to: pasteboard, expectedChangeCount: stale)
            fatalError("Stale OCR overwrote newer clipboard")
        } catch MoriError.clipboardChanged {}
        precondition(pasteboard.changeCount == current && pasteboard.string(forType: .string) == "new external copy")
        print("PASS: final clipboard commit rejects stale image and text results")
    }

    @MainActor
    static func checkLaunchAndDiagnostics() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let lockURL = directory.appendingPathComponent("resident.lock")
        var first: InstanceLock? = try InstanceLock(url: lockURL)
        precondition(first != nil)
        let duplicateLock = try InstanceLock(url: lockURL)
        precondition(duplicateLock == nil)
        withExtendedLifetime(first) {}
        first = nil
        let second = try InstanceLock(url: lockURL)
        precondition(second != nil)
        let reportURL = directory.appendingPathComponent("report.json")
        let normal = try LaunchMode.parse([])
        let diagnostic = try LaunchMode.parse(["--diagnose", reportURL.path, "--select-region"])
        precondition(normal == .normal)
        precondition(diagnostic == .diagnostic(output: reportURL, selectRegion: true))
        for arguments in [["--diagnose"], ["--diagnose", "--select-region"], ["--select-region"], ["--diagnose", "a", "--diagnose", "b"]] {
            do {
                _ = try LaunchMode.parse(arguments)
                fatalError("Invalid diagnostic arguments accepted")
            } catch {}
        }
        let report = CaptureDiagnostics.Report(permissionGranted: false, signingRequirement: "test")
        try CaptureDiagnostics.save(report, to: reportURL)
        let decoded = try JSONDecoder().decode(CaptureDiagnostics.Report.self, from: Data(contentsOf: reportURL))
        precondition(decoded.signingRequirement == "test")
        do {
            try CaptureDiagnostics.save(report, to: directory.appendingPathComponent("missing/report.json"))
            fatalError("Unwritable diagnostic output silently accepted")
        } catch {}
        withExtendedLifetime(second) {}
        print("PASS: resident lock exclusion/release, diagnostic argument validation and report write failures")
    }

    static func checkSelectionGeometry() {
        let viewSize = CGSize(width: 600, height: 400)
        let imageSize = CGSize(width: 1200, height: 800)
        let topLeft = SelectionGeometry.pixelRect(selection: CGRect(x: 0, y: 300, width: 100, height: 100),
                                                  viewSize: viewSize, imageSize: imageSize)
        precondition(topLeft == CGRect(x: 0, y: 0, width: 200, height: 200), "Retina/top-left mapping failed")
        let bottomRight = SelectionGeometry.pixelRect(selection: CGRect(x: 500, y: 0, width: 100, height: 100),
                                                      viewSize: viewSize, imageSize: imageSize)
        precondition(bottomRight == CGRect(x: 1000, y: 600, width: 200, height: 200))
        let reverse = SelectionGeometry.pixelRect(selection: CGRect(x: 100, y: 400, width: -100, height: -100),
                                                  viewSize: viewSize, imageSize: imageSize)
        precondition(reverse == topLeft, "Reverse drag differs")
        let clipped = SelectionGeometry.pixelRect(selection: CGRect(x: -20, y: 300, width: 120, height: 120),
                                                  viewSize: viewSize, imageSize: imageSize)
        precondition(clipped == topLeft, "Selection should clip to display")
        precondition(SelectionGeometry.pixelRect(selection: CGRect(x: 10, y: 10, width: 1, height: 1),
                                                 viewSize: viewSize, imageSize: imageSize) == nil)
        precondition(SelectionGeometry.pixelRect(selection: CGRect(x: 700, y: 0, width: 20, height: 20),
                                                 viewSize: viewSize, imageSize: imageSize) == nil)
        let fractional = SelectionGeometry.pixelRect(selection: CGRect(x: 10.2, y: 20.2, width: 50, height: 40),
                                                      viewSize: viewSize, imageSize: CGSize(width: 900, height: 600))!
        precondition(fractional == CGRect(x: 15, y: 509, width: 76, height: 61))
        print("PASS: Retina and fractional scaling, vertical origin, reverse drag, bounds and tiny selection")
    }

    @MainActor
    static func checkRegionCopy(pasteboard: NSPasteboard, image: CGImage) async throws {
        try ClipboardWriter.write(text: "keep on cancel", to: pasteboard)
        let before = pasteboard.changeCount
        let cancelled = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in image },
                                       selectRegion: { _, _ in nil })
        let cancelledResult = await cancelled.copy(displayID: 1)
        precondition(cancelledResult == .cancelled)
        precondition(pasteboard.changeCount == before && !cancelled.busy && cancelled.lastCopiedChangeCount == nil)
        precondition(cancelled.status.contains("已取消"))

        let cropped = image.cropping(to: CGRect(x: 40, y: 40, width: 240, height: 100))!
        let selected = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in image },
                                      selectRegion: { _, display in
            precondition(display == 1)
            return cropped
        })
        let selectedResult = await selected.copy(displayID: 1)
        precondition(selectedResult == .copied)
        let decoded = NSBitmapImageRep(data: pasteboard.data(forType: .png)!)!
        precondition(decoded.pixelsWide == 240 && decoded.pixelsHigh == 100)
        precondition(pasteboard.string(forType: .string) == nil, "Default copy should produce an image")
        precondition(selected.lastCopiedChangeCount == pasteboard.changeCount && !selected.busy)

        let raced = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in image },
                                   selectRegion: { _, _ in
            try ClipboardWriter.write(text: "copied during selection", to: pasteboard)
            return cropped
        })
        await raced.copy(displayID: 1)
        precondition(pasteboard.string(forType: .string) == "copied during selection")
        precondition(raced.lastCopiedChangeCount == nil && !raced.busy)

        let full = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in image },
                                  selectRegion: { _, _ in fatalError("Full screen must skip selection") })
        await full.copy(displayID: 1, region: false)
        let decodedFull = NSBitmapImageRep(data: pasteboard.data(forType: .png)!)!
        precondition(decodedFull.pixelsWide == image.width && decodedFull.pixelsHigh == image.height)

        let textRegion = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in image },
                                        selectRegion: { source, _ in
            source.cropping(to: CGRect(x: 0, y: 0, width: 1200, height: 140))
        })
        await textRegion.copy(asText: true, displayID: 1)
        let text = pasteboard.string(forType: .string) ?? ""
        precondition(text.contains("Mori OCR 12345") && !text.contains("两数之和"), "OCR must use the selected region")
        print("PASS: cancellation, default cropped image, clipboard race, full-screen bypass and region-only OCR")
    }

    @MainActor
    static func checkController(pasteboard: NSPasteboard, image: CGImage) async throws {
        try ClipboardWriter.write(text: "existing clipboard", to: pasteboard)
        let before = pasteboard.changeCount
        let denied = CopyController(pasteboard: pasteboard, hasPermission: { false }, captureImage: { _ in
            fatalError("Unauthorized copy must not call the screen capture API")
        })
        let deniedResult = await denied.copy(asText: false, displayID: 1, region: false)
        precondition(deniedResult == .failed)
        precondition(pasteboard.changeCount == before && denied.lastCopiedChangeCount == nil)
        precondition(!denied.busy)
        print("PASS: denied permission skips capture and preserves clipboard")

        let failed = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in
            throw MoriError.message("test capture failure")
        })
        let failedResult = await failed.copy(asText: false, displayID: 1, region: false)
        precondition(failedResult == .failed)
        precondition(pasteboard.changeCount == before && failed.lastCopiedChangeCount == nil)
        precondition(!failed.busy)
        print("PASS: capture failure preserves clipboard and releases busy state")

        let raced = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in
            try ClipboardWriter.write(text: "new user copy", to: pasteboard)
            return image
        })
        await raced.copy(asText: false, displayID: 1, region: false)
        precondition(pasteboard.string(forType: .string) == "new user copy")
        precondition(raced.lastCopiedChangeCount == nil)
        print("PASS: a newer clipboard operation wins over the screenshot result")

        let success = CopyController(pasteboard: pasteboard, hasPermission: { true }, captureImage: { _ in image })
        await success.copy(asText: false, displayID: 1, region: false)
        precondition(success.lastCopiedChangeCount == pasteboard.changeCount)
        precondition(pasteboard.canReadObject(forClasses: [NSImage.self], options: nil))
        await success.copy(asText: true, displayID: 1, region: false)
        let copied = pasteboard.string(forType: .string) ?? ""
        precondition(copied.contains("Mori OCR 12345") && copied.contains("两数之和"))
        precondition(success.lastCopiedChangeCount == pasteboard.changeCount && !success.busy)
        print("PASS: capture controller writes image and asynchronously recognized text")
    }

    @MainActor
    static func makeFixture() -> CGImage {
        let width = 1200
        let height = 280
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Mori OCR 12345" as NSString).draw(at: NSPoint(x: 40, y: 155), withAttributes: [
            .font: NSFont.systemFont(ofSize: 64),
            .foregroundColor: NSColor.black
        ])
        ("题目 两数之和" as NSString).draw(at: NSPoint(x: 40, y: 40), withAttributes: [
            .font: NSFont.systemFont(ofSize: 56),
            .foregroundColor: NSColor.black
        ])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }
}
