import CoreAudio
import Foundation

/// Приглушает звук на время диктовки: музыка не мешает говорить, а в режиме гарнитуры
/// не звучит громко и «телефонно».
///
/// Тонкость Bluetooth-наушников: у них две независимые громкости — одна для музыки (A2DP),
/// другая для режима связи (HFP), в который они переходят, пока открыт микрофон. Поэтому
/// одной установки мало: в момент включения микрофона наушники берут своё сохранённое
/// значение для режима связи и снова играют громко. Приходится всё время записи следить
/// за устройством и приглушать каждую громкость, которая появилась.
final class PlaybackDucker {
    private struct Profile {
        let device: AudioDeviceID
        let elements: [AudioObjectPropertyElement]
        let originals: [Float]
        let ducked: [Float]
    }

    /// До какого уровня приглушаем: 10% от полной громкости устройства.
    private static let target: Float = 0.10
    private static let pollInterval: TimeInterval = 0.2
    private static let retryInterval: TimeInterval = 0.5
    /// Сколько ждём, пока вернётся «музыкальный» профиль наушников после режима связи.
    private static let maxRetries = 120
    /// Насколько громкость могла измениться сама (человек покрутил ползунок) — тогда
    /// своё значение не возвращаем.
    private static let raiseTolerance: Float = 0.05
    private static let defaultsKey = "duckedPlayback"

    /// Идёт диктовка и мы следим за громкостью.
    private var isDucking = false
    /// Устройство вывода, которое приглушали последним: чтобы заметить смену и успеть
    /// приглушить новое.
    private var lastDevice: AudioDeviceID?
    /// Профили гарнитуры, которые специально не трогали: A2DP заменится режимом связи.
    private var skipped: Set<String> = []
    private var profiles: [String: Profile] = [:]
    private var pending: [String: Profile] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var retryTimer: DispatchSourceTimer?
    private var retriesLeft = 0

    /// Приглушить устройство вывода, если с него что-то играет.
    func duck() {
        guard !isDucking else { return }
        stopTimers()
        if !pending.isEmpty {
            finishPending()
        }
        isDucking = true
        lastDevice = nil
        duckCurrentOutput()
        startPollTimer()
    }

    /// Вернуть громкость, которая была до диктовки.
    func restore() {
        guard isDucking else { return }
        isDucking = false
        stopPollTimer()
        pending.merge(profiles) { current, _ in current }
        profiles = [:]
        skipped = []
        lastDevice = nil
        restoreAvailable()
        if pending.isEmpty {
            Self.clearSaved()
        } else {
            retriesLeft = Self.maxRetries
            startRetryTimer()
        }
    }

    /// Если прошлый запуск оборвался на середине диктовки, звук остался приглушённым.
    /// Возвращаем его при старте — но только если с тех пор громкость не меняли.
    func restoreLeftoverFromPreviousRun() {
        defer { Self.clearSaved() }
        guard let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey),
              let entries = saved["profiles"] as? [[String: Any]],
              let output = Self.defaultOutputDevice() else { return }
        for entry in entries {
            guard let uid = entry["uid"] as? String,
                  let device = Self.device(forUID: uid), device == output,
                  let elements = entry["elements"] as? [Int],
                  let original = entry["original"] as? [Double],
                  let ducked = entry["ducked"] as? [Double],
                  elements.count == original.count, elements.count == ducked.count else { continue }
            for (index, element) in elements.enumerated() {
                guard let element = AudioObjectPropertyElement(exactly: element) else { continue }
                guard let current = Self.volume(device, element),
                      abs(current - Float(ducked[index])) <= Self.raiseTolerance else { continue }
                _ = Self.setVolume(device, element, Float(original[index]))
            }
        }
    }

    // MARK: - Приглушение

    private func startPollTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.pollInterval, repeating: Self.pollInterval)
        timer.setEventHandler { [weak self] in
            guard let self, self.isDucking else { return }
            self.duckCurrentOutput()
        }
        timer.resume()
        pollTimer = timer
    }

    /// Следим за текущим выходом, а не за тем, что был в начале: AirPods на время записи
    /// уходят в режим связи, а система может и вовсе перевести звук на динамики. В обоих
    /// случаях появляется новое устройство или новый профиль громкости — его и глушим.
    private func duckCurrentOutput() {
        guard let device = Self.defaultOutputDevice() else { return }
        if device != lastDevice {
            Self.log(
                "выход: \(Self.describe(device)), профили \(Self.volumeElements(device)), звук идёт: \(Self.isPlaying(device) ? "да" : "нет")"
            )
            lastDevice = device
        }
        guard Self.isPlaying(device) else { return }
        duckProfiles(of: device)
    }

    private func duckProfiles(of device: AudioDeviceID) {
        let elements = Self.volumeElements(device)
        guard !elements.isEmpty else { return }
        let key = Self.key(device, elements)
        guard profiles[key] == nil, !skipped.contains(key) else { return }

        if Self.isHeadsetMode(device), elements != [kAudioObjectPropertyElementMain] {
            // Микрофон и наушники — одно устройство. Как только откроется микрофон, наушники
            // уйдут в режим связи со своей отдельной громкостью, и музыкальную они не используют.
            // Её не трогаем: после записи она вернётся на прежний уровень сама. Глушим только
            // громкость режима связи, когда она появится.
            skipped.insert(key)
            Self.log("жду режим связи: A2DP-профиль \(Self.describe(device)) не трогаю")
            return
        }

        var originals: [Float] = []
        var ducked: [Float] = []
        for element in elements {
            guard let value = Self.volume(device, element) else { continue }
            let target = min(value, Self.target)
            guard Self.setVolume(device, element, target) else { continue }
            originals.append(value)
            ducked.append(target)
        }
        guard !originals.isEmpty else { return }

        profiles[key] = Profile(device: device, elements: elements, originals: originals, ducked: ducked)
        Self.save(Array(profiles.values) + Array(pending.values))
        Self.log(
            "приглушил \(Self.describe(device)) [\(Self.keyElements(elements))]: \(Self.percent(originals[0])) → \(Self.percent(ducked[0]))"
        )
    }

    // MARK: - Возврат громкости

    private func startRetryTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.retryInterval, repeating: Self.retryInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.restoreAvailable()
            self.retriesLeft -= 1
            guard self.pending.isEmpty || self.retriesLeft <= 0 else { return }
            self.stopRetryTimer()
            self.finishPending()
        }
        timer.resume()
        retryTimer = timer
    }

    /// Возвращает громкость тех профилей, которые сейчас доступны у своих устройств.
    /// Например, в режиме связи есть только своя громкость; музыкальная появится позже,
    /// когда наушники вернутся в обычный режим, — её подхватит повторная попытка.
    private func restoreAvailable() {
        guard !pending.isEmpty else { return }
        for (key, profile) in pending {
            guard profile.elements.allSatisfy({ Self.volume(profile.device, $0) != nil }) else { continue }
            var restored = false
            for (index, element) in profile.elements.enumerated() {
                guard let current = Self.volume(profile.device, element) else { continue }
                // Если человек успел сделать громче, чем было до диктовки, — его воля сильнее.
                guard current <= profile.originals[index] + Self.raiseTolerance else { continue }
                if Self.setVolume(profile.device, element, profile.originals[index]) {
                    restored = true
                }
            }
            pending.removeValue(forKey: key)
            if restored {
                Self.log(
                    "вернул \(Self.describe(profile.device)): \(Self.percent(profile.ducked[0])) → \(Self.percent(profile.originals[0]))"
                )
            }
        }
        if pending.isEmpty {
            Self.clearSaved()
        } else {
            Self.save(Array(pending.values))
        }
    }

    private func finishPending() {
        restoreAvailable()
        if let profile = pending.values.first {
            Self.log(
                "звук остался на \(Self.percent(profile.ducked[0])): \(Self.describe(profile.device)) так и не вернулось"
            )
        }
        pending = [:]
        Self.clearSaved()
    }

    // MARK: - Таймеры

    private func stopPollTimer() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func stopRetryTimer() {
        retryTimer?.cancel()
        retryTimer = nil
    }

    private func stopTimers() {
        stopPollTimer()
        stopRetryTimer()
    }

    // MARK: - CoreAudio

    private static func systemObject() -> AudioObjectID {
        AudioObjectID(kAudioObjectSystemObject)
    }

    /// Профиль громкости: устройство плюс набор его элементов. У встроенных динамиков
    /// элемент один, у наушников их два, а в режиме связи появляется третий набор.
    private static func key(_ device: AudioDeviceID, _ elements: [AudioObjectPropertyElement]) -> String {
        "\(device):" + elements.map(String.init).joined(separator: ",")
    }

    private static func keyElements(_ elements: [AudioObjectPropertyElement]) -> String {
        elements.map(String.init).joined(separator: ",")
    }

    private static func percent(_ value: Float) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private static func describe(_ device: AudioDeviceID) -> String {
        "\(deviceName(device) ?? "устройство") (id \(device))"
    }

    private static func deviceName(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr else { return nil }
        return name as String
    }

    /// Журнал приглушения: ~/Library/Logs/TinyDictation.log. Пишется только на диктовке
    /// и только о громкости — что нашлось, что приглушили, что вернули.
    private static func log(_ message: String) {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/TinyDictation.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        text += "[\(stamp)] \(message)\n"
        if text.count > 16_000 {
            text = String(text.suffix(12_000))
        }
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// Микрофон и наушники — одно и то же Bluetooth-устройство: значит, при записи оно уйдёт
    /// в режим связи и возьмёт свою громкость для этого режима. У Bluetooth-гарнитуры вход
    /// и выход — два отдельных устройства с общим корнем в UID: «…:input» и «…:output».
    private static func isHeadsetMode(_ device: AudioDeviceID) -> Bool {
        guard let outputUID = baseUID(device), let inputDevice = defaultInputDevice(),
              let inputUID = baseUID(inputDevice) else { return false }
        return outputUID == inputUID && transportType(device) == kAudioDeviceTransportTypeBluetooth
    }

    private static func baseUID(_ device: AudioDeviceID) -> String? {
        guard let uid = deviceUID(device) else { return nil }
        for suffix in [":input", ":output"] where uid.hasSuffix(suffix) {
            return String(uid.dropLast(suffix.count))
        }
        return uid
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(systemObject(), &address, 0, nil, &size, &device)
        guard status == noErr, device != 0 else { return nil }
        return device
    }

    private static func transportType(_ device: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(systemObject(), &address, 0, nil, &size, &device)
        guard status == noErr, device != 0 else { return nil }
        return device
    }

    /// У встроенных динамиков громкость живёт на главном элементе, у Bluetooth-наушников —
    /// на каналах, а в режиме связи переезжает на главный. Возвращаем тот набор, который
    /// устройство поддерживает прямо сейчас.
    private static func volumeElements(_ device: AudioDeviceID) -> [AudioObjectPropertyElement] {
        var main = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(device, &main), volume(device, kAudioObjectPropertyElementMain) != nil {
            return [kAudioObjectPropertyElementMain]
        }
        var elements: [AudioObjectPropertyElement] = []
        for raw in 1...8 {
            let element = AudioObjectPropertyElement(raw)
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(device, &address) {
                elements.append(element)
            }
        }
        return elements
    }

    private static func volume(_ device: AudioDeviceID, _ element: AudioObjectPropertyElement) -> Float? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    @discardableResult
    private static func setVolume(_ device: AudioDeviceID, _ element: AudioObjectPropertyElement, _ value: Float) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var level = Float32(min(max(value, 0), 1))
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &level) == noErr
    }

    /// Что-то сейчас играет через это устройство?
    private static func isPlaying(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    private static func deviceUID(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, !(uid as String).isEmpty else { return nil }
        return uid as String
    }

    private static func device(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var identifier: CFString = uid as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &identifier) {
            AudioObjectGetPropertyData(
                systemObject(),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                $0,
                &size,
                &device
            )
        }
        guard status == noErr, device != 0 else { return nil }
        return device
    }

    private static func save(_ profiles: [Profile]) {
        guard !profiles.isEmpty else { return }
        let entries: [[String: Any]] = profiles.compactMap { profile in
            guard let uid = deviceUID(profile.device) else { return nil }
            return [
                "uid": uid,
                "elements": profile.elements.map { Int($0) },
                "original": profile.originals.map { Double($0) },
                "ducked": profile.ducked.map { Double($0) }
            ]
        }
        guard !entries.isEmpty else { return }
        UserDefaults.standard.set(["profiles": entries], forKey: defaultsKey)
    }

    private static func clearSaved() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}
