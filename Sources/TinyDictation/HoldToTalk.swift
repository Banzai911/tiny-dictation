import AppKit

/// Push-to-talk on the right Option key: press to speak, release to send the text to the active app.
/// The global key monitor requires the Input Monitoring permission.
final class HoldToTalk {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private var globalFlags: Any?
    private var localFlags: Any?
    private var globalKeys: Any?
    private var localKeys: Any?
    private var holding = false

    static let rightOptionKeyCode: UInt16 = 61

    var isMonitoring: Bool { globalFlags != nil }

    func start() {
        guard globalFlags == nil else { return }
        globalFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlags(event.keyCode, event.modifierFlags)
        }
        globalKeys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            self?.handleKey()
        }
        localFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlags(event.keyCode, event.modifierFlags)
            return event
        }
        localKeys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey()
            return event
        }
    }

    func handleFlags(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
        if keyCode == Self.rightOptionKeyCode {
            if flags.contains(.option) {
                // Do not start if right Option is part of a Cmd/Ctrl shortcut.
                guard !holding,
                      !flags.contains(.command),
                      !flags.contains(.control) else { return }
                holding = true
                onStart?()
            } else if holding {
                holding = false
                onStop?()
            }
            return
        }

        guard holding else { return }
        if flags.contains(.command) || flags.contains(.control) {
            cancel()
        }
    }

    /// Any key pressed while holding means a shortcut or a typed symbol, not dictation.
    func handleKey() {
        guard holding else { return }
        cancel()
    }

    private func cancel() {
        holding = false
        onCancel?()
    }
}
