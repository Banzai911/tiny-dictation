import AppKit
import Carbon.HIToolbox
import Foundation

/// Глобальный хоткей через Carbon: работает без разрешения «Универсальный доступ».
final class HotKey {
    private var reference: EventHotKeyRef?
    private var handlerReference: EventHandlerRef?
    private let action: () -> Void

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 1, &eventType, context, &handlerReference) == noErr else {
            return nil
        }
        let identifier = EventHotKeyID(signature: OSType(0x54445831), id: 1)
        guard RegisterEventHotKey(keyCode, modifiers, identifier, GetApplicationEventTarget(), 0, &reference) == noErr else {
            return nil
        }
    }

    deinit {
        if let reference {
            UnregisterEventHotKey(reference)
        }
        if let handlerReference {
            RemoveEventHandler(handlerReference)
        }
    }

    fileprivate func fire() {
        DispatchQueue.main.async { [action] in action() }
    }
}

private func hotKeyCallback(
    _ call: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return noErr }
    Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue().fire()
    return noErr
}
