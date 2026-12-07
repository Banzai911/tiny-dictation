import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum State {
        case idle
        case recording
        case stopping
    }

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var hotKey: HotKey?
    private let hold = HoldToTalk()
    private let engine = SpeechEngine()
    private let audio = AudioCapture()
    private let ducker = PlaybackDucker()
    private let hud = HUD()
    private let polisher = TextPolisher()

    private var state: State = .idle
    private var lastText = ""
    private var targetApp: NSRunningApplication?
    private var holdStartedAt: Date?
    private var hudWork: DispatchWorkItem?

    private var languages: String {
        UserDefaults.standard.string(forKey: "languages") ?? "ru"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // If the previous run stopped mid-dictation, the volume was left lowered.
        ducker.restoreLeftoverFromPreviousRun()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Order matters: updateIcon reads the menu items.
        updateMenu()
        updateIcon()

        hold.onStart = { [weak self] in self?.beginDictation() }
        hold.onStop = { [weak self] in self?.endDictation() }
        hold.onCancel = { [weak self] in self?.cancelDictation() }
        hold.start()

        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in
            self?.toggleDictation()
        }

        requestMicrophoneAccess()
        checkPermissions()
        loadModels()
    }

    func applicationWillTerminate(_ notification: Notification) {
        audio.stop()
        ducker.restore()
    }

    // MARK: - Model

    private func loadModels() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let directory = try modelDirectory()
                try engine.loadModels(from: directory)
                NSLog("tinyasr model loaded: %@", directory.path)
                DispatchQueue.main.async { [self] in
                    updateIcon()
                }
            } catch {
                DispatchQueue.main.async {
                    self.showError(
                        "Model failed to load",
                        error.localizedDescription + "\n\nExpected files: en-ru-uk.tzf and silero_vad.onnx."
                    )
                }
            }
        }
    }

    private func modelDirectory() throws -> URL {
        if let custom = ProcessInfo.processInfo.environment["TINYASR_MODEL_DIR"] {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        if let resources = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: resources.appendingPathComponent("en-ru-uk.tzf").path) {
            return resources
        }
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("resources", isDirectory: true)
        if FileManager.default.fileExists(atPath: local.appendingPathComponent("en-ru-uk.tzf").path) {
            return local
        }
        throw EngineError.model("model files were not found")
    }

    // MARK: - Dictation

    @objc private func toggleDictation() {
        switch state {
        case .idle:
            beginDictation()
        case .recording:
            endDictation()
        case .stopping:
            break
        }
    }

    private func beginDictation() {
        guard state == .idle else { return }
        guard engine.isLoaded else {
            NSSound.beep()
            return
        }
        guard ensureMicrophoneAccess() else { return }

        state = .recording
        holdStartedAt = Date()
        targetApp = NSWorkspace.shared.frontmostApplication

        engine.onUpdate = { [weak self] text in
            self?.hud.update(text: text)
        }
        engine.start(
            languages: languages,
            startLanguage: languages.split(separator: ",").first.map(String.init) ?? "ru"
        )
        audio.onSamples = { [weak self] samples in
            self?.engine.append(samples: samples)
        }
        // Duck before recording starts: once the microphone is on, the headset has already
        // switched modes and there is no telling whether anything was playing before.
        ducker.duck()
        do {
            try audio.start()
        } catch {
            ducker.restore()
            engine.cancel()
            state = .idle
            showError("Recording did not start", error.localizedDescription)
            return
        }

        // The HUD is delayed so that a short tap does not make it flash.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .recording else { return }
            self.hud.show()
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        updateIcon()
    }

    private func endDictation() {
        guard state == .recording else { return }
        state = .stopping
        hudWork?.cancel()
        audio.stop()
        ducker.restore()

        let elapsed = Date().timeIntervalSince(holdStartedAt ?? Date())
        guard elapsed >= 0.3 else {
            engine.cancel()
            hud.hide()
            state = .idle
            updateIcon()
            return
        }

        hud.showProcessing()
        updateIcon()

        engine.finish { [weak self] text in
            guard let self else { return }
            self.deliver(text)
        }
    }

    private func deliver(_ transcript: String) {
        let raw = TranscriptRepair.repair(transcript)
        guard !raw.isEmpty else {
            hud.hide()
            state = .idle
            updateIcon()
            return
        }

        let insert: (String) -> Void = { [weak self] final in
            guard let self else { return }
            self.lastText = final
            self.hud.hide()
            self.state = .idle
            self.updateIcon()
            TextInserter.insert(final, target: self.targetApp)
            if !TextInserter.isTrusted {
                self.offerAccessibility()
            }
        }

        guard TextPolisher.isEnabled else {
            insert(raw)
            return
        }
        hud.showProcessing()
        polisher.polish(raw, language: languages) { corrected in
            insert(corrected)
        }
    }

    private func cancelDictation() {
        guard state == .recording else { return }
        state = .idle
        hudWork?.cancel()
        audio.stop()
        ducker.restore()
        engine.cancel()
        hud.hide()
        updateIcon()
    }

    private func updateIcon() {
        let name = state == .idle ? "mic" : "mic.fill"
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Dictation")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.contentTintColor = state == .idle ? nil : .systemRed
        updateMenuState()
    }

    /// The menu hints at the method that works right now: holding right Option when Input
    /// Monitoring is granted, otherwise the fallback shortcut, which always registers.
    private var dictationHint: String {
        CGPreflightListenEventAccess() ? "hold right ⌥" : "⌥⌘D"
    }

    private func updateMenuState() {
        menu.item(at: 0)?.title = state == .idle ? "Start dictation (\(dictationHint))" : "Stop and insert"
        menu.item(at: 0)?.isEnabled = engine.isLoaded
        menu.item(at: 1)?.isEnabled = !lastText.isEmpty
    }

    // MARK: - Permissions

    private func requestMicrophoneAccess() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
    }

    private func ensureMicrophoneAccess() -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            requestMicrophoneAccess()
            return false
        default:
            showError(
                "No microphone access",
                "Allow microphone access in System Settings → Privacy & Security → Microphone."
            )
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
            return false
        }
    }

    private func checkPermissions() {
        if !CGPreflightListenEventAccess() {
            CGRequestListenEventAccess()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self, !CGPreflightListenEventAccess() else { return }
                guard !UserDefaults.standard.bool(forKey: "askedInputMonitoring") else { return }
                UserDefaults.standard.set(true, forKey: "askedInputMonitoring")
                self.offerInputMonitoring()
            }
        }
    }

    private func offerInputMonitoring() {
        let alert = NSAlert()
        alert.messageText = "Input Monitoring is required"
        alert.informativeText = """
        To start dictation by holding the right Option key, allow the app to use Input \
        Monitoring: System Settings → Privacy & Security → Input Monitoring.

        Without this permission the ⌥⌘D shortcut still works. Restart the app after granting it.
        """
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        }
    }

    private func offerAccessibility() {
        TextInserter.requestPermission()
        let alert = NSAlert()
        alert.messageText = "Text copied, but not pasted"
        alert.informativeText = """
        To let the app paste text by itself, allow it in Accessibility: \
        System Settings → Privacy & Security → Accessibility.

        The text is already on the clipboard — paste it with ⌘V.
        """
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    @objc private func showPermissionState() {
        let monitoring = CGPreflightListenEventAccess() ? "granted" : "not granted"
        let accessibility = TextInserter.isTrusted ? "granted" : "not granted"
        let alert = NSAlert()
        alert.messageText = "Permissions"
        alert.informativeText = """
        Input Monitoring (right Option): \(monitoring)
        Accessibility (pasting text): \(accessibility)
        """
        alert.addButton(withTitle: "Open Input Monitoring")
        alert.addButton(withTitle: "Open Accessibility")
        alert.addButton(withTitle: "Close")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        case .alertSecondButtonReturn:
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        default:
            break
        }
    }

    // MARK: - Menu

    private func updateMenu() {
        let start = NSMenuItem(
            title: state == .idle ? "Start dictation (\(dictationHint))" : "Stop and insert",
            action: #selector(toggleDictation),
            keyEquivalent: ""
        )
        start.target = self
        start.isEnabled = engine.isLoaded
        menu.addItem(start)

        let retry = NSMenuItem(title: "Insert last transcript", action: #selector(insertLast), keyEquivalent: "")
        retry.target = self
        retry.isEnabled = !lastText.isEmpty
        menu.addItem(retry)

        menu.addItem(.separator())

        let languageItem = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        let languageMenu = NSMenu()
        let options = [("ru", "Russian"), ("en", "English"), ("ru,en", "Russian + English")]
        for (code, title) in options {
            let item = NSMenuItem(title: title, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = code
            item.state = languages == code ? .on : .off
            languageMenu.addItem(item)
        }
        languageItem.submenu = languageMenu
        menu.addItem(languageItem)

        menu.addItem(.separator())

        let polish = NSMenuItem(title: "Clean up text (DeepSeek / OpenCode)", action: #selector(togglePolish(_:)), keyEquivalent: "")
        polish.target = self
        polish.state = TextPolisher.isEnabled ? .on : .off
        menu.addItem(polish)


        let permissions = NSMenuItem(title: "Check permissions…", action: #selector(showPermissionState), keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)

        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        statusItem.button?.target = self
        statusItem.button?.action = #selector(showMenu)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    /// We pop the menu up at the cursor ourselves: assigned through statusItem.menu, it showed
    /// up on another screen than the clicked one when several displays were connected.
    @objc private func showMenu() {
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func insertLast() {
        TextInserter.insert(lastText, target: targetApp)
    }

    @objc private func togglePolish(_ sender: NSMenuItem) {
        TextPolisher.isEnabled.toggle()
        sender.state = TextPolisher.isEnabled ? .on : .off
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        UserDefaults.standard.set(code, forKey: "languages")
        for item in sender.menu?.items ?? [] {
            item.state = (item.representedObject as? String) == code ? .on : .off
        }
    }

    // MARK: - Errors

    private func showError(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    private func openSettings(_ url: String) {
        guard let link = URL(string: url) else { return }
        NSWorkspace.shared.open(link)
    }
}
