// Проверка логики удержания правой Option без глобальных событий.
import AppKit

@main
struct HoldTest {
    static func main() {
        let hold = HoldToTalk()
        var events: [String] = []
        hold.onStart = { events.append("start") }
        hold.onStop = { events.append("stop") }
        hold.onCancel = { events.append("cancel") }

        // 1. Обычное удержание: нажал — отпустил.
        hold.handleFlags(61, [.option])
        hold.handleFlags(61, [])
        // 2. Нажатие в составе ⌥⌘: старт не должен произойти.
        hold.handleFlags(61, [.option, .command])
        hold.handleFlags(61, [])
        // 3. Удержание, затем Cmd — отмена.
        hold.handleFlags(61, [.option])
        hold.handleFlags(55, [.option, .command])
        hold.handleFlags(61, [])
        // 4. Удержание, затем буква — отмена.
        hold.handleFlags(61, [.option])
        hold.handleKey()
        hold.handleFlags(61, [])
        // 5. Левая Option не запускает.
        hold.handleFlags(58, [.option])
        hold.handleFlags(58, [])

        let expected = "start,stop,start,cancel,start,cancel"
        let actual = events.joined(separator: ",")
        print(actual)
        print(actual == expected ? "OK" : "FAIL: ожидалось \(expected)")
    }
}
