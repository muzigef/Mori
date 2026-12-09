import AppKit
import Carbon

@MainActor
final class HotKeyManager {
    enum Action: UInt32 {
        case image = 1
        case text = 2
        case quit = 3
        case controls = 4
        case fullImage = 5
    }

    private var references: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    var onAction: ((Action) -> Void)?

    func register() throws {
        unregister()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                          EventParamType(typeEventHotKeyID), nil,
                                          MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard status == noErr, identifier.signature == 0x53425247,
                  let action = Action(rawValue: identifier.id) else {
                return OSStatus(eventNotHandledErr)
            }
            // Carbon application events are delivered on the main run loop.
            MainActor.assumeIsolated {
                Unmanaged<HotKeyManager>.fromOpaque(context).takeUnretainedValue().onAction?(action)
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard result == noErr else {
            throw MoriError.message("无法注册快捷键处理器（\(result)）。")
        }

        let modifiers = UInt32(cmdKey | controlKey | optionKey)
        let bindings: [(Action, UInt32)] = [(.image, UInt32(kVK_ANSI_1)),
                                             (.text, UInt32(kVK_ANSI_2)),
                                             (.fullImage, UInt32(kVK_ANSI_3)),
                                             (.quit, UInt32(kVK_ANSI_0)),
                                             (.controls, UInt32(kVK_ANSI_Comma))]
        for (action, keyCode) in bindings {
            var reference: EventHotKeyRef?
            let identifier = EventHotKeyID(signature: 0x53425247, id: action.rawValue)
            let status = RegisterEventHotKey(keyCode, modifiers, identifier,
                                            GetApplicationEventTarget(), 0, &reference)
            guard status == noErr, let reference else {
                unregister()
                throw MoriError.message("快捷键注册失败（\(status)），可能已被其他软件占用。")
            }
            references.append(reference)
        }
    }

    func unregister() {
        references.forEach { UnregisterEventHotKey($0) }
        references.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
    }
}
