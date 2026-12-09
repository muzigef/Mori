import AppKit

enum SelectionGeometry {
    /// AppKit uses bottom-left points; CGImage crops use top-left pixels.
    static func pixelRect(selection: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let clipped = selection.standardized.intersection(CGRect(origin: .zero, size: viewSize))
        guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { return nil }
        let scaleX = imageSize.width / viewSize.width
        let scaleY = imageSize.height / viewSize.height
        return CGRect(x: clipped.minX * scaleX,
                      y: (viewSize.height - clipped.maxY) * scaleY,
                      width: clipped.width * scaleX,
                      height: clipped.height * scaleY)
            .integral.intersection(CGRect(origin: .zero, size: imageSize))
    }
}

@MainActor
final class RegionSelector: NSObject {
    private var panel: SelectionPanel?
    private var continuation: CheckedContinuation<CGImage?, Never>?
    private var keyMonitor: Any?
    private let escapeKey = SelectionEscapeKey()

    static func select(image: CGImage, displayID: CGDirectDisplayID) async throws -> CGImage? {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else {
            throw MoriError.message("所选屏幕已断开，请移动鼠标到目标屏幕后重试。")
        }
        try Task.checkCancellation()
        let selector = RegionSelector()
        selector.escapeKey.onCancel = { [weak selector] in selector?.finish(nil) }
        try selector.escapeKey.register()
        defer { selector.escapeKey.unregister() }
        let result = await withTaskCancellationHandler {
            await selector.run(image: image, screen: screen)
        } onCancel: {
            Task { @MainActor in selector.finish(nil) }
        }
        // Keep the owner alive for the whole suspension, including optimized builds.
        withExtendedLifetime(selector) {}
        return result
    }

    private func run(image: CGImage, screen: NSScreen) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let panel = SelectionPanel(contentRect: screen.frame,
                                       styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.level = .screenSaver
            panel.isOpaque = true
            panel.backgroundColor = .black
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), image: image)
            view.onFinish = { [weak self] image in self?.finish(image) }
            panel.contentView = view
            self.panel = panel
            NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(focusLost),
                                                   name: NSWindow.didResignKeyNotification, object: panel)
            // A local monitor handles Escape even when AppKit routes it as a key equivalent.
            // The selection view explicitly opts into keyboard focus for this nonactivating panel.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                let handled = MainActor.assumeIsolated {
                    guard let self, self.continuation != nil else { return false }
                    self.finish(nil)
                    return true
                }
                return handled ? nil : event
            }
            NSApp.unhideWithoutActivation()
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
    }

    @objc private func screenChanged() { finish(nil) }
    @objc private func focusLost() { finish(nil) }

    private func finish(_ image: CGImage?) {
        guard let continuation else { return }
        self.continuation = nil
        escapeKey.unregister()
        NotificationCenter.default.removeObserver(self)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        NSCursor.arrow.set()
        continuation.resume(returning: image)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class SelectionView: NSView {
    private let image: CGImage
    private let preview: NSImage
    private var anchor: CGPoint?
    private var selection = CGRect.zero
    var onFinish: ((CGImage?) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override var isOpaque: Bool { true }

    init(frame: CGRect, image: CGImage) {
        self.image = image
        self.preview = NSImage(cgImage: image, size: frame.size)
        super.init(frame: frame)
        setAccessibilityLabel("拖动框选截图区域，松开复制图片，Escape 取消")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        preview.draw(in: bounds)
        let shade = NSBezierPath(rect: bounds)
        shade.appendRect(selection)
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.38).setFill()
        shade.fill()
        if !selection.isEmpty {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            border.stroke()
        }
        let pixels = SelectionGeometry.pixelRect(selection: selection, viewSize: bounds.size,
                                                imageSize: CGSize(width: image.width, height: image.height))
        let hint = pixels.map { "\(Int($0.width)) × \(Int($0.height)) 像素 · 松开完成 · Esc 取消" }
            ?? "拖动框选区域 · 松开完成 · Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white
        ]
        let size = (hint as NSString).size(withAttributes: attributes)
        let box = CGRect(x: (bounds.width - size.width) / 2 - 14, y: 32,
                         width: size.width + 28, height: size.height + 20)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        (hint as NSString).draw(at: CGPoint(x: box.minX + 14, y: box.minY + 10), withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y),
                           width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard anchor != nil else { return }
        mouseDragged(with: event)
        anchor = nil
        guard let rect = SelectionGeometry.pixelRect(selection: selection, viewSize: bounds.size,
                                                     imageSize: CGSize(width: image.width, height: image.height)),
              let cropped = image.cropping(to: rect) else {
            selection = .zero
            needsDisplay = true
            return
        }
        onFinish?(cropped)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish?(nil) }
    }

    override func cancelOperation(_ sender: Any?) { onFinish?(nil) }
    override func rightMouseDown(with event: NSEvent) { onFinish?(nil) }
}
