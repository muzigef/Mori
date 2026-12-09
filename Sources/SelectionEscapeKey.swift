import AppKit
import Carbon

/// Own Escape only for the duration of an active selection. Unlike a keyDown
/// responder, a Carbon hot key is delivered even if another app retains focus.
@MainActor
final class SelectionEscapeKey {
    static let signature: OSType = 0x4D4F5249 // MORI; separate from resident shortcuts.
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onCancel: (() -> Void)?

    func register() throws {
        unregister()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            return MainActor.assumeIsolated {
                guard identifier.signature == SelectionEscapeKey.signature, identifier.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                Unmanaged<SelectionEscapeKey>.fromOpaque(context).takeUnretainedValue().onCancel?()
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else {
            unregister()
            throw MoriError.message("无法准备 Esc 取消操作（\(status)）。")
        }
        let identifier = EventHotKeyID(signature: Self.signature, id: 1)
        let result = RegisterEventHotKey(UInt32(kVK_Escape), 0, identifier,
                                         GetApplicationEventTarget(), 0, &reference)
        guard result == noErr, reference != nil else {
            unregister()
            throw MoriError.message("Esc 取消键被其他程序占用（\(result)），请关闭冲突程序后重试。")
        }
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
