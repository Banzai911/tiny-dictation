// Checks the right Option hold logic without global events.
import AppKit

@main
struct HoldTest {
    static func main() {
        let hold = HoldToTalk()
        var events: [String] = []
        hold.onStart = { events.append("start") }
        hold.onStop = { events.append("stop") }
        hold.onCancel = { events.append("cancel") }

        // 1. Plain hold: press, release.
        hold.handleFlags(61, [.option])
        hold.handleFlags(61, [])
        // 2. Press as part of ⌥⌘: must not start.
        hold.handleFlags(61, [.option, .command])
        hold.handleFlags(61, [])
        // 3. Hold, then Cmd: cancel.
        hold.handleFlags(61, [.option])
        hold.handleFlags(55, [.option, .command])
        hold.handleFlags(61, [])
        // 4. Hold, then a letter: cancel.
        hold.handleFlags(61, [.option])
        hold.handleKey()
        hold.handleFlags(61, [])
        // 5. Left Option does not start.
        hold.handleFlags(58, [.option])
        hold.handleFlags(58, [])

        let expected = "start,stop,start,cancel,start,cancel"
        let actual = events.joined(separator: ",")
        print(actual)
        print(actual == expected ? "OK" : "FAIL: expected \(expected)")
    }
}
