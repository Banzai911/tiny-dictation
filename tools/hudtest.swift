// Checks the HUD with long text: shows the panel for two seconds.
import AppKit

@main
struct HUDTest {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let hud = HUD()
        hud.show()
        hud.update(text: String(repeating: "Это длинная фраза для проверки прокрутки. ", count: 12))

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            hud.hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                app.terminate(nil)
            }
        }
        app.run()
    }
}
