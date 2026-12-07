import AppKit

/// Floating HUD with the live transcript during dictation.
/// Shows the end of the text: with long speech you see the latest words, not the first.
final class HUD {
    private let panel: NSPanel
    private let statusLabel: NSTextField
    private let textView: NSTextView

    init() {
        let width: CGFloat = 560
        let height: CGFloat = 180
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        let blur = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 16
        blur.layer?.masksToBounds = true
        panel.contentView = blur

        statusLabel = NSTextField(labelWithString: "Listening…")
        statusLabel.frame = NSRect(x: 20, y: height - 30, width: width - 40, height: 18)
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        blur.addSubview(statusLabel)

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 14, width: width - 40, height: height - 50))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true

        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width - 40, height: height - 50))
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 15)
        textView.textColor = .labelColor
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        blur.addSubview(scroll)

        panel.alphaValue = 0
    }

    func show() {
        positionOnActiveScreen()
        textView.string = ""
        statusLabel.stringValue = "Listening…"
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func update(text: String) {
        textView.string = text
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        textView.scrollToEndOfDocument(nil)
    }

    func showProcessing() {
        statusLabel.stringValue = "Cleaning up text…"
    }

    func hide() {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            self.panel.orderOut(nil)
        })
    }

    private func positionOnActiveScreen() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let frame = panel.frame
        let x = visible.midX - frame.width / 2
        let y = visible.minY + 140
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
