import AppKit
import Carbon

/// Sends events only through this test application's handlers, using a generated
/// image. It does not capture the desktop or inject input into another application.
@main
@MainActor
final class RegionInteractionTests: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = RegionInteractionTests()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                try await runTests()
                print("PASS: region interaction suite")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("FAILED: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    func runTests() async throws {
        let context = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        let image = context.makeImage()!
        for action in ["escape", "right-click", "task-cancel", "screen-change", "drag", "escape"] {
            let selection = Task { @MainActor in
                try await RegionSelector.select(image: image, displayID: CGMainDisplayID())
            }
            // Bound waits so a focus/continuation regression fails instead of hanging.
            let timeout = Task { @MainActor in
                try await Task.sleep(for: .seconds(5))
                FileHandle.standardError.write(Data("FAILED: selection did not finish for \(action)\n".utf8))
                exit(1)
            }
            let deadline = Date().addingTimeInterval(2)
            while !NSApp.windows.contains(where: { $0.isVisible && $0 is NSPanel }) && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0 is NSPanel }) else {
                throw MoriError.message("Selection overlay was not presented")
            }
            let size = window.contentView!.bounds.size
            switch action {
            case "escape":
                // Deliver through the same Carbon handler used by the temporary global
                // Escape registration; deliberately do not depend on app/key-window focus.
                var event: EventRef?
                precondition(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                         0, EventAttributes(0), &event) == noErr)
                var identifier = EventHotKeyID(signature: SelectionEscapeKey.signature, id: 1)
                precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                                                EventParamType(typeEventHotKeyID),
                                                MemoryLayout<EventHotKeyID>.size, &identifier) == noErr)
                precondition(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
                ReleaseEvent(event)
            case "task-cancel": selection.cancel()
            case "screen-change":
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            case "right-click":
                postMouse(.rightMouseDown, point: CGPoint(x: 30, y: 30), window: window)
            default:
                postMouse(.leftMouseDown, point: CGPoint(x: 30, y: 30), window: window)
                postMouse(.leftMouseDragged, point: CGPoint(x: 230, y: 130), window: window)
                postMouse(.leftMouseUp, point: CGPoint(x: 230, y: 130), window: window)
            }
            let result = try await selection.value
            timeout.cancel()
            if action == "drag" {
                let expected = SelectionGeometry.pixelRect(selection: CGRect(x: 30, y: 30, width: 200, height: 100),
                                                           viewSize: size, imageSize: CGSize(width: 1200, height: 800))!
                guard result?.width == Int(expected.width), result?.height == Int(expected.height) else {
                    throw MoriError.message("Drag returned incorrect crop dimensions")
                }
            } else if result != nil {
                throw MoriError.message("Cancelled selection returned an image")
            }
            guard !window.isVisible else { throw MoriError.message("Selection overlay was left visible") }
            print("PASS: \(action) finishes selection and closes the overlay")
        }
    }

    func postMouse(_ type: NSEvent.EventType, point: CGPoint, window: NSWindow) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }
}
