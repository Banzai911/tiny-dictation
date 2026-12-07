import CoreAudio
import Foundation

/// Lowers playback during dictation, so music does not get in the way and does not sound
/// loud and "telephone-like" in headset mode.
///
/// Bluetooth headphones have two independent volumes: one for music (A2DP) and one for
/// call mode (HFP), which they enter while the microphone is open. Setting it once is not
/// enough: when the microphone turns on, the headphones load their saved call-mode value
/// and play loudly again. So we watch the device for the whole recording and duck every
/// volume that shows up.
final class PlaybackDucker {
    private struct Profile {
        let device: AudioDeviceID
        let elements: [AudioObjectPropertyElement]
        let originals: [Float]
        let ducked: [Float]
    }

    /// Level to duck to: 10% of the device's full volume.
    private static let target: Float = 0.10
    private static let pollInterval: TimeInterval = 0.2
    private static let retryInterval: TimeInterval = 0.5
    /// How long to wait for the headphones' music profile to come back after call mode.
    private static let maxRetries = 120
    /// How much the volume may drift (the user moved the slider) before we stop restoring
    /// our value.
    private static let raiseTolerance: Float = 0.05
    private static let defaultsKey = "duckedPlayback"

    /// Dictation is in progress and we are watching the volume.
    private var isDucking = false
    /// The output device ducked last, to notice a switch and duck the new one in time.
    private var lastDevice: AudioDeviceID?
    /// Headset profiles left alone on purpose: call mode will replace A2DP.
    private var skipped: Set<String> = []
    private var profiles: [String: Profile] = [:]
    private var pending: [String: Profile] = [:]
    private var pollTimer: DispatchSourceTimer?
    private var retryTimer: DispatchSourceTimer?
    private var retriesLeft = 0

    /// Duck the output device if something is playing through it.
    func duck() {
        guard !isDucking else { return }
        // Do not drop pending: it holds the original volumes not restored yet.
        stopTimers()
        isDucking = true
        lastDevice = nil
        duckCurrentOutput()
        startPollTimer()
    }

    /// Restore the volume from before the dictation.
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

    /// If the previous run stopped mid-dictation, the volume was left lowered. Restore it on
    /// start, but only if it has not been changed since.
    func restoreLeftoverFromPreviousRun() {
        defer { Self.clearSaved() }
        guard let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey),
              let entries = saved["profiles"] as? [[String: Any]] else { return }
        for entry in entries {
            guard let uid = entry["uid"] as? String,
                  let device = Self.device(forUID: uid),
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

    // MARK: - Ducking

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

    /// We follow the current output, not the initial one: AirPods switch to call mode while
    /// recording, and the system may even move audio to the speakers. Either way a new device
    /// or volume profile appears, and that is what we duck.
    private func duckCurrentOutput() {
        guard let device = Self.defaultOutputDevice() else { return }
        if device != lastDevice {
            Self.log(
                "output: \(Self.describe(device)), volume elements \(Self.volumeElements(device)), playing: \(Self.isPlaying(device) ? "yes" : "no")"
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
        if let profile = profiles[key] {
            reduck(profile)
            return
        }
        guard !skipped.contains(key) else { return }

        if Self.isHeadsetMode(device), elements != [kAudioObjectPropertyElementMain] {
            // Microphone and headphones are one device. Once the microphone opens, the headphones
            // enter call mode with its own volume and stop using the music one. We leave the music
            // volume alone: it comes back by itself after recording. Only the call-mode volume is
            // ducked, once it appears.
            skipped.insert(key)
            Self.log("waiting for headset mode: leaving the A2DP profile of \(Self.describe(device)) alone")
            return
        }

        var duckedElements: [AudioObjectPropertyElement] = []
        var originals: [Float] = []
        var ducked: [Float] = []
        let unrestored = pending[key]
        for element in elements {
            guard var value = Self.volume(device, element) else { continue }
            let target = min(value, Self.target)
            guard Self.setVolume(device, element, target) else { continue }
            // Still ducked from the previous dictation — take the original value from there.
            if let unrestored, let index = unrestored.elements.firstIndex(of: element),
               value <= unrestored.ducked[index] + Self.raiseTolerance {
                value = unrestored.originals[index]
            }
            duckedElements.append(element)
            originals.append(value)
            ducked.append(target)
        }
        guard !originals.isEmpty else { return }
        pending.removeValue(forKey: key)

        // The profile holds only the ducked elements: elements, original and ducked volumes share
        // indices, otherwise a skipped channel would get another channel's volume back.
        profiles[key] = Profile(device: device, elements: duckedElements, originals: originals, ducked: ducked)
        Self.save(Array(profiles.values) + Array(pending.values))
        Self.log(
            "ducked \(Self.describe(device)) [\(Self.keyElements(duckedElements))]: \(Self.percent(originals[0])) → \(Self.percent(ducked[0]))"
        )
    }

    /// After the microphone turns on, headphones may put their saved volume back over ours,
    /// so we keep checking it for the whole recording.
    private func reduck(_ profile: Profile) {
        for (index, element) in profile.elements.enumerated() {
            guard let current = Self.volume(profile.device, element),
                  current > profile.ducked[index] + Self.raiseTolerance else { continue }
            if Self.setVolume(profile.device, element, profile.ducked[index]) {
                Self.log("ducked again \(Self.describe(profile.device)): \(Self.percent(current)) → \(Self.percent(profile.ducked[index]))")
            }
        }
    }

    // MARK: - Restoring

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

    /// Restores the profiles currently available on their devices. In call mode, for example,
    /// only its own volume exists; the music one appears later, when the headphones return to
    /// normal mode, and a retry picks it up.
    private func restoreAvailable() {
        guard !pending.isEmpty else { return }
        for (key, profile) in pending {
            guard profile.elements.allSatisfy({ Self.volume(profile.device, $0) != nil }) else { continue }
            var restored = false
            for (index, element) in profile.elements.enumerated() {
                guard let current = Self.volume(profile.device, element) else { continue }
                // If the user has made it louder than before the dictation, their choice wins.
                guard current <= profile.originals[index] + Self.raiseTolerance else { continue }
                if Self.setVolume(profile.device, element, profile.originals[index]) {
                    restored = true
                }
            }
            pending.removeValue(forKey: key)
            if restored {
                Self.log(
                    "restored \(Self.describe(profile.device)): \(Self.percent(profile.ducked[0])) → \(Self.percent(profile.originals[0]))"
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
                "volume left at \(Self.percent(profile.ducked[0])): \(Self.describe(profile.device)) did not come back"
            )
        }
        pending = [:]
        Self.clearSaved()
    }

    // MARK: - Timers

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

    /// A volume profile: a device plus a set of its elements. Built-in speakers have one
    /// element, headphones have two, and call mode brings a third set.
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
        "\(deviceName(device) ?? "device") (id \(device))"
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

    /// Ducking log: ~/Library/Logs/TinyDictation.log. Written only during dictation and only
    /// about volume: what was found, ducked and restored.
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

    /// Microphone and headphones are the same Bluetooth device, so recording will switch it to
    /// call mode with that mode's volume. A Bluetooth headset exposes input and output as two
    /// devices sharing a UID root: "…:input" and "…:output".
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

    /// Built-in speakers keep the volume on the main element, Bluetooth headphones on the
    /// channels, and in call mode it moves to the main one. Returns the set the device
    /// supports right now.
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

    /// Is something playing through this device right now?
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
