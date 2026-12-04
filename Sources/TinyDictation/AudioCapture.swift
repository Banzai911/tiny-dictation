import AVFoundation
import Foundation

/// Запись с микрофона и приведение к формату tinyasr: моно, 16 кГц, Float32.
final class AudioCapture {
    /// Движок создаётся заново на каждую диктовку: он запоминает формат устройства,
    /// которое было входом в момент старта. После переключения входа (подключили
    /// Bluetooth-гарнитуру или, наоборот, сняли её) старый формат даёт тишину —
    /// движок запускается, но колбэк не приходит. Свежий движок читает формат
    /// текущего устройства и записывает нормально.
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var running = false
    private var receivedSamples = 0
    private var peak: Float = 0
    private var inputDescription = ""
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    var onSamples: (([Float]) -> Void)?

    static func requestPermission(_ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        default:
            completion(false)
        }
    }

    func start() throws {
        guard !running, engine == nil else { return }
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        receivedSamples = 0
        peak = 0
        inputDescription = String(format: "%.0f Гц, каналов %u", inputFormat.sampleRate, inputFormat.channelCount)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            self.engine = nil
            throw AudioError.noInput
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            self.engine = nil
            throw AudioError.converter
        }
        self.converter = converter

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            self.engine = nil
            self.converter = nil
            throw error
        }
        running = true
    }

    func stop() {
        guard running, let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        converter = nil
        running = false
        if receivedSamples == 0 {
            NSLog("Запись: с входа (%@) не пришло ни одного буфера — тишина", inputDescription)
        } else {
            NSLog("Запись: %@, %ld сэмплов 16 кГц, пик %.3f", inputDescription, receivedSamples, peak)
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, statusPointer in
            if supplied {
                statusPointer.pointee = .noDataNow
                return nil
            }
            supplied = true
            statusPointer.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return }

        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        receivedSamples += samples.count
        for value in samples where abs(value) > peak {
            peak = abs(value)
        }
        onSamples?(samples)
    }
}

enum AudioError: LocalizedError {
    case noInput
    case converter

    var errorDescription: String? {
        switch self {
        case .noInput:
            return "Микрофон не найден или недоступен."
        case .converter:
            return "Не удалось включить преобразование звука к 16 кГц."
        }
    }
}
