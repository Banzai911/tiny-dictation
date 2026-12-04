import AppKit
import ApplicationServices

/// Вставка готового текста в активное приложение сочетанием ⌘V.
/// Буфер обмена используется как транспорт на доли секунды и восстанавливается.
/// Требует разрешения «Универсальный доступ» (Accessibility).
enum TextInserter {
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    /// Вставляет текст в приложение, которое было активным в начале диктовки.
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
            // Вернуть прежний буфер, если пользователь ничего не скопировал за это время.
            // Без «Универсального доступа» вставка не сработает — тогда текст остаётся в буфере.
            guard isTrusted, pasteboard.changeCount == ownChangeCount else { return }
            restore(savedItems, to: pasteboard)
        }
    }

    /// Курсор остаётся после вставки, поэтому следующая диктовка приклеилась бы к точке.
    /// Пробел едет вместе с текстом в буфере: отдельное нажатие может опередить вставку.
    private static func withTrailingSpace(_ text: String) -> String {
        if text.hasSuffix("\n") || text.hasSuffix(" ") {
            return text
        }
        return text + " "
    }

    /// Копия содержимого буфера по типам: NSPasteboardItem нельзя записать обратно напрямую.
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
