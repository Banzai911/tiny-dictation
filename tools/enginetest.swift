// Прогон через тот же путь, что в приложении: стрим по кускам, затем полноконтекстный проход.
// Использование: enginetest <модель-директория> <аудиофайл>
import AVFoundation
import Foundation

func loadAudio(_ path: String) -> [Float] {
    let file = try! AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    let converter = AVAudioConverter(from: file.processingFormat, to: format)!
    let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try! file.read(into: input)

    let output = AVAudioPCMBuffer(pcmFormat: format,
                                  frameCapacity: AVAudioFrameCount(Double(file.length) * 16_000.0 / file.processingFormat.sampleRate) + 128)!
    var supplied = false
    var error: NSError?
    _ = converter.convert(to: output, error: &error) { _, status in
        if supplied { status.pointee = .endOfStream; return nil }
        supplied = true
        status.pointee = .haveData
        return input
    }
    guard let channel = output.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
}

@main
struct EngineTest {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3 else {
            print("usage: enginetest <model-dir> <audio>")
            exit(2)
        }

        let engine = SpeechEngine()
        do {
            try engine.loadModels(from: URL(fileURLWithPath: args[1]))
        } catch {
            print("model load failed: \(error.localizedDescription)")
            exit(1)
        }

        let pcm = loadAudio(args[2])
        print("audio: \(String(format: "%.2f", Double(pcm.count) / 16000.0)) s")

        engine.start(languages: "ru", startLanguage: "ru")

        // Так же, как AudioCapture: куски по 2048 сэмплов.
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + 2048, pcm.count)
            engine.append(samples: Array(pcm[offset..<end]))
            offset = end
        }

        var done = false
        let started = Date()
        engine.finish { text in
            print("time: \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            print("TEXT: \(text)")
            done = true
        }
        while !done {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }
}
