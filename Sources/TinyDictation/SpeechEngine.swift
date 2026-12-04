import AVFoundation
import Foundation

/// Обёртка над tinyasr: загрузка моделей, сессия распознавания, сборка текста.
final class SpeechEngine {
    private var models: OpaquePointer?
    private var session: OpaquePointer?
    private var committed: [String] = []
    private var partial: String = ""
    private var pending: [Float] = []
    /// Вся запись целиком: по ней в конце делается второй, полноконтекстный проход.
    private var recorded: [Float] = []
    /// Длиннее пяти минут: запись обрезана, полный проход по ней врал бы про конец фразы.
    private var recordedTruncated = false
    private var languages = "ru"
    private var chunkSamples = 1600
    private let queue = DispatchQueue(label: "ru.tinydictation.asr", qos: .userInteractive)

    /// Пять минут: дальше полноконтекстный проход не запускаем — это уже не диктовка, а запись.
    private static let maxRecordedSamples = 16_000 * 300

    /// Живой текст (окончательный + недописанное предложение). Вызывается на главном потоке.
    var onUpdate: ((String) -> Void)?

    private(set) var isLoaded = false

    func loadModels(from directory: URL) throws {
        let asrURL = directory.appendingPathComponent("en-ru-uk.tzf")
        let vadURL = directory.appendingPathComponent("silero_vad.onnx")
        let asr = try Data(contentsOf: asrURL)
        let vad = try Data(contentsOf: vadURL)

        var errorBuffer = [CChar](repeating: 0, count: 256)
        let loaded: OpaquePointer? = asr.withUnsafeBytes { asrBytes in
            vad.withUnsafeBytes { vadBytes in
                tinyasr_load(
                    asrBytes.bindMemory(to: UInt8.self).baseAddress,
                    asrBytes.count,
                    vadBytes.bindMemory(to: UInt8.self).baseAddress,
                    vadBytes.count,
                    &errorBuffer,
                    errorBuffer.count
                )
            }
        }
        guard let loaded else {
            throw EngineError.model(String(cString: errorBuffer))
        }
        models = loaded
        tinyasr_set_threads(loaded, Self.performanceCores())
        chunkSamples = max(160, Int(tinyasr_chunk_ms(loaded)) * 16)
        isLoaded = true
    }

    func start(languages: String, startLanguage: String) {
        queue.async { [self] in
            guard let models else { return }
            if let old = session {
                tinyasr_session_free(old)
            }
            committed = []
            partial = ""
            pending = []
            recorded = []
            recordedTruncated = false
            self.languages = languages
            session = tinyasr_session_new(models, languages, startLanguage, nil, 4, 0)
        }
    }

    func append(samples: [Float]) {
        queue.async { [self] in
            guard let session else { return }
            pending.append(contentsOf: samples)
            if !recordedTruncated {
                if recorded.count + samples.count <= Self.maxRecordedSamples {
                    recorded.append(contentsOf: samples)
                } else {
                    recordedTruncated = true
                }
            }
            while pending.count >= chunkSamples {
                let chunk = Array(pending.prefix(chunkSamples))
                pending.removeFirst(chunkSamples)
                push(session, chunk)
            }
        }
    }

    /// Прервать запись без распознавания: сессия освобождается, накопленный текст выбрасывается.
    func cancel() {
        queue.async { [self] in
            if let session {
                tinyasr_session_free(session)
                self.session = nil
            }
            committed = []
            partial = ""
            pending = []
            recorded = []
            recordedTruncated = false
        }
    }

    func finish(completion: @escaping (String) -> Void) {
        queue.async { [self] in
            guard let session else {
                DispatchQueue.main.async { completion("") }
                return
            }
            if !pending.isEmpty {
                push(session, pending)
                pending = []
            }
            if let json = tinyasr_session_finish(session) {
                consume(String(cString: json))
            }
            tinyasr_session_free(session)
            self.session = nil

            var text = committed.joined(separator: " ")
            if text.isEmpty {
                text = partial
            }

            // Второй проход видит фразу целиком, а не по куску, поэтому увереннее выбирает
            // между похожими словами («есть ли» против «если»). Стоит десятые доли секунды.
            let whole = fullPass()
            if !whole.isEmpty {
                text = whole
            }

            committed = []
            partial = ""
            recorded = []
            DispatchQueue.main.async { completion(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    /// Полноконтекстный проход: вся запись разом, тем же движком и той же моделью.
    /// Пустая строка — если аудио не влезло в лимит или движок ничего не вернул: тогда
    /// остаётся текст стрима, чтобы диктовка в любом случае что-то вставила.
    private func fullPass() -> String {
        guard let models, !recorded.isEmpty, !recordedTruncated else { return "" }
        guard let file = tinyasr_file_new(models, recorded, recorded.count, languages, 4) else { return "" }
        defer { tinyasr_file_free(file) }

        var words: [String] = []
        while let json = tinyasr_file_next(file) {
            guard let data = String(cString: json).data(using: .utf8),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            words.append(contentsOf: items.compactMap { $0["text"] as? String })
        }
        return words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func push(_ session: OpaquePointer, _ pcm: [Float]) {
        let json = pcm.withUnsafeBufferPointer { buffer in
            tinyasr_session_push(session, buffer.baseAddress, buffer.count)
        }
        if let json {
            consume(String(cString: json))
        }
    }

    private func consume(_ json: String) {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let events = parsed as? [[String: Any]] else { return }

        var changed = false
        for event in events {
            switch event["type"] as? String {
            case "commit":
                for word in Self.words(from: event["words"]) {
                    committed.append(word)
                }
                // Окончательный текст заменил недописанное предложение.
                partial = ""
                changed = true
            case "partial":
                var words = Self.words(from: event["open"])
                words.append(contentsOf: Self.words(from: event["tail"]))
                partial = words.joined(separator: " ")
                changed = true
            default:
                break
            }
        }
        guard changed else { return }

        let text = [committed.joined(separator: " "), partial]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        DispatchQueue.main.async { [self] in
            onUpdate?(text)
        }
    }

    private static func words(from value: Any?) -> [String] {
        guard let items = value as? [[String: Any]] else { return [] }
        return items.compactMap { $0["text"] as? String }
    }

    private static func performanceCores() -> UInt32 {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 {
            return UInt32(count)
        }
        return UInt32(ProcessInfo.processInfo.activeProcessorCount)
    }
}

enum EngineError: LocalizedError {
    case model(String)

    var errorDescription: String? {
        switch self {
        case .model(let reason):
            return "Не удалось загрузить модель: \(reason)"
        }
    }
}
