import AppKit
import ApplicationServices

/// Pastes the finished text into the active app with ⌘V.
/// The clipboard is a transport for a fraction of a second and is then restored.
/// Requires the Accessibility permission.
enum TextInserter {
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    /// Pastes into the app that was active when the dictation started.
    static func insert(_ text: String, target: NSRunningApplication? = nil) {
        guard !text.isEmpty else { return }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let needsActivation = target.map { $0.processIdentifier != frontmost?.processIdentifier } ?? false
        if needsActivation, let target, !target.isTerminated {
            target.activate(options: [])
        }

        let pasteboard = NSPasteboard.general
        let savedItems = snapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(withTrailingSpace(text), forType: .string)
        let ownChangeCount = pasteboard.changeCount

        let delay: TimeInterval = needsActivation ? 0.3 : 0.12
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            postCommandV()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.6) {
            // Restore the previous clipboard if the user has copied nothing in the meantime.
            // Without Accessibility the paste fails — then the text stays on the clipboard.
            guard isTrusted, pasteboard.changeCount == ownChangeCount else { return }
            restore(savedItems, to: pasteboard)
        }
    }

    /// The cursor stays after the paste, so the next dictation would stick to the period.
    /// The space travels with the text: a separate keypress could overtake the paste.
    private static func withTrailingSpace(_ text: String) -> String {
        if text.hasSuffix("\n") || text.hasSuffix(" ") {
            return text
        }
        return text + " "
    }

    /// Copy of the clipboard by type: NSPasteboardItem cannot be written back directly.
    static func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var stored: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    stored[type] = data
                }
            }
            return stored
        }
    }

    static func restore(_ saved: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !saved.isEmpty else { return }
        let items = saved.map { stored -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in stored {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(items)
    }

    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        let keyV: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
