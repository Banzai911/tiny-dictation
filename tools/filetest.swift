// Полноконтекстный прогон распознавания на аудиофайле (тот путь, что tinyasr_file_*).
// Использование: filetest <модель-директория> <аудиофайл> [языки] [beam]
import AVFoundation
import Foundation

func loadModels(_ directory: String) -> OpaquePointer? {
    let asr = try! Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("en-ru-uk.tzf"))
    let vad = try! Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("silero_vad.onnx"))
    var err = [CChar](repeating: 0, count: 256)
    return asr.withUnsafeBytes { a in
        vad.withUnsafeBytes { v in
            tinyasr_load(a.bindMemory(to: UInt8.self).baseAddress, a.count,
                         v.bindMemory(to: UInt8.self).baseAddress, v.count,
                         &err, err.count)
        }
    }
}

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

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: filetest <model-dir> <audio> [langs] [beam]")
    exit(2)
}
let modelDir = args[1]
let audioPath = args[2]
let langs = args.count > 3 ? args[3] : "ru"
let beam = UInt32(args.count > 4 ? Int(args[4]) ?? 4 : 4)

guard let models = loadModels(modelDir) else {
    print("model load failed")
    exit(1)
}
tinyasr_set_threads(models, 4)
let pcm = loadAudio(audioPath)

let started = Date()
guard let file = tinyasr_file_new(models, pcm, pcm.count, langs, beam) else {
    print("file failed")
    exit(1)
}
var words: [String] = []
while let ptr = tinyasr_file_next(file) {
    let json = String(cString: ptr)
    if let data = json.data(using: .utf8),
       let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        for item in items {
            if let text = item["text"] as? String { words.append(text) }
        }
    }
}
tinyasr_file_free(file)
let elapsed = Date().timeIntervalSince(started)
print("beam: \(beam), audio: \(String(format: "%.2f", Double(pcm.count) / 16000.0)) s, pass: \(String(format: "%.2f", elapsed)) s")
print("TEXT: " + words.joined(separator: " "))
