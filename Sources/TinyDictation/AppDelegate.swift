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
        // Если прошлый запуск оборвался во время диктовки, звук остался приглушённым.
        ducker.restoreLeftoverFromPreviousRun()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
        updateMenu()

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

    // MARK: - Модель

    private func loadModels() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let directory = try modelDirectory()
                try engine.loadModels(from: directory)
                NSLog("Модель tinyasr загружена: %@", directory.path)
                DispatchQueue.main.async { [self] in
                    updateIcon()
                }
            } catch {
                DispatchQueue.main.async {
                    self.showError(
                        "Модель не загрузилась",
                        error.localizedDescription + "\n\nОжидаемые файлы: en-ru-uk.tzf и silero_vad.onnx."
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
        throw EngineError.model("файлы модели не найдены рядом с приложением")
    }

    // MARK: - Диктовка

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
        // Музыку приглушаем до старта записи: как только микрофон включится, звучит уже
        // гарнитура, и понять, играло ли что-то до неё, будет нельзя.
        ducker.duck()
        do {
            try audio.start()
        } catch {
            ducker.restore()
            engine.cancel()
            state = .idle
            showError("Запись не началась", error.localizedDescription)
            return
        }

        // Подсказку показываем с задержкой: короткое нажатие не должно мигать на экране.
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
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Диктовка")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.contentTintColor = state == .idle ? nil : .systemRed
        updateMenuState()
    }

    /// В меню подсказываем тот способ, который сейчас работает: удержание правой Option
    /// при разрешённом мониторинге ввода, иначе запасное сочетание, которое регистрируется всегда.
    private var dictationHint: String {
        CGPreflightListenEventAccess() ? "удерживать правую ⌥" : "⌥⌘D"
    }

    private func updateMenuState() {
        guard let menu = statusItem.menu else { return }
        menu.item(at: 0)?.title = state == .idle ? "Начать диктовку (\(dictationHint))" : "Остановить и вставить"
        menu.item(at: 0)?.isEnabled = engine.isLoaded
        menu.item(at: 1)?.isEnabled = !lastText.isEmpty
    }

    // MARK: - Разрешения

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
                "Нет доступа к микрофону",
                "Разрешите микрофон в «Системные настройки → Конфиденциальность и безопасность → Микрофон»."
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
        alert.messageText = "Нужен «Мониторинг ввода»"
        alert.informativeText = """
        Чтобы диктовка начиналась по удержанию правой клавиши Option, разрешите приложению \
        «Мониторинг ввода»: Системные настройки → Конфиденциальность и безопасность → Мониторинг ввода.

        Без этого разрешения остаётся сочетание ⌥⌘D. После выдачи разрешения приложение нужно перезапустить.
        """
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Позже")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        }
    }

    private func offerAccessibility() {
        TextInserter.requestPermission()
        let alert = NSAlert()
        alert.messageText = "Текст скопирован, но не вставлен"
        alert.informativeText = """
        Чтобы приложение вставляло текст само, разрешите ему «Универсальный доступ»: \
        Системные настройки → Конфиденциальность и безопасность → Универсальный доступ.

        Текст уже в буфере обмена — вставьте его через ⌘V.
        """
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Позже")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    @objc private func showPermissionState() {
        let monitoring = CGPreflightListenEventAccess() ? "разрешён" : "нет"
        let accessibility = TextInserter.isTrusted ? "разрешён" : "нет"
        let alert = NSAlert()
        alert.messageText = "Разрешения"
        alert.informativeText = """
        Мониторинг ввода (правая Option): \(monitoring)
        Универсальный доступ (вставка текста): \(accessibility)
        """
        alert.addButton(withTitle: "Открыть «Мониторинг ввода»")
        alert.addButton(withTitle: "Открыть «Универсальный доступ»")
        alert.addButton(withTitle: "Закрыть")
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

    // MARK: - Меню

    private func updateMenu() {
        let menu = NSMenu()

        let start = NSMenuItem(
            title: state == .idle ? "Начать диктовку (\(dictationHint))" : "Остановить и вставить",
            action: #selector(toggleDictation),
            keyEquivalent: ""
        )
        start.target = self
        start.isEnabled = engine.isLoaded
        menu.addItem(start)

        let retry = NSMenuItem(title: "Вставить последний текст", action: #selector(insertLast), keyEquivalent: "")
        retry.target = self
        retry.isEnabled = !lastText.isEmpty
        menu.addItem(retry)

        menu.addItem(.separator())

        let languageItem = NSMenuItem(title: "Язык", action: nil, keyEquivalent: "")
        let languageMenu = NSMenu()
        let options = [("ru", "Русский"), ("en", "English"), ("ru,en", "Русский + English")]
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

        let polish = NSMenuItem(title: "Проверять текст (DeepSeek)", action: #selector(togglePolish(_:)), keyEquivalent: "")
        polish.target = self
        polish.state = TextPolisher.isEnabled ? .on : .off
        menu.addItem(polish)


        let permissions = NSMenuItem(title: "Проверить разрешения…", action: #selector(showPermissionState), keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)

        let quit = NSMenuItem(title: "Выход", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        statusItem.menu = menu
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

    // MARK: - Ошибки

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
