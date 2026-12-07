// Checks text cleanup: ./build/polishtest [phrase]
import Foundation

@main
struct PolishTest {
    static func main() {
        let polisher = TextPolisher()
        var done = false
        let started = Date()
        let sample = CommandLine.arguments.count > 1
            ? CommandLine.arguments[1...].joined(separator: " ")
            : "привет это проверка распознавания русской речи сегодня третье декабря я тестирую маленькую модель на маке"

        polisher.polish(sample, language: "ru") { text in
            print("time: \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            print("result: \(text)")
            done = true
        }
        while !done {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // A reply later than the deadline is still worth seeing in the log.
        RunLoop.main.run(until: Date().addingTimeInterval(1))
    }
}
