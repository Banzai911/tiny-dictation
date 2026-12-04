// Тестовый прогон распознавания на аудиофайле тем же способом, что и в приложении.
// Использование: transcribe <модель-директория> <аудиофайл> [языки]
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
    print("usage: transcribe <model-dir> <audio> [langs]")
    exit(2)
}
let modelDir = args[1]
let audioPath = args[2]
let langs = args.count > 3 ? args[3] : "ru"

guard let models = loadModels(modelDir) else {
    print("model load failed")
    exit(1)
}
tinyasr_set_threads(models, 4)
let chunk = max(160, Int(tinyasr_chunk_ms(models)) * 16)
let pcm = loadAudio(audioPath)
print("samples: \(pcm.count) (\(Double(pcm.count) / 16000.0) s), chunk: \(chunk)")

guard let session = tinyasr_session_new(models, langs, langs.split(separator: ",").first.map(String.init), nil, 4, 0) else {
    print("session failed")
    exit(1)
}

var committed: [String] = []
var partial = ""
var offset = 0
while offset < pcm.count {
    let end = min(offset + chunk, pcm.count)
    let piece = Array(pcm[offset..<end])
    if let jsonPtr = piece.withUnsafeBufferPointer({ tinyasr_session_push(session, $0.baseAddress, $0.count) }) {
        let json = String(cString: jsonPtr)
        if let data = json.data(using: .utf8),
           let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for event in events {
                switch event["type"] as? String {
                case "commit":
                    for w in (event["words"] as? [[String: Any]] ?? []) {
                        if let t = w["text"] as? String { committed.append(t) }
                    }
                case "partial":
                    var words: [String] = []
                    for key in ["open", "tail"] {
                        for w in ((event[key] as? [[String: Any]]) ?? []) {
                            if let t = w["text"] as? String { words.append(t) }
                        }
                    }
                    partial = words.joined(separator: " ")
                default: break
                }
            }
        }
    }
    offset = end
}
if let jsonPtr = tinyasr_session_finish(session) {
    let json = String(cString: jsonPtr)
    if let data = json.data(using: .utf8),
       let events = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        for event in events where (event["type"] as? String) == "commit" {
            for w in (event["words"] as? [[String: Any]] ?? []) {
                if let t = w["text"] as? String { committed.append(t) }
            }
        }
        print("finish events: \(events.map { $0["type"] as? String ?? "?" })")
    }
}
tinyasr_session_free(session)
print("TEXT: " + committed.joined(separator: " "))
print("PARTIAL: " + partial)
