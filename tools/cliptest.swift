import AppKit

@main
struct ClipTest {
    static func main() {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString("исходный текст", forType: .string)
        pb.writeObjects([item])

        let saved = TextInserter.snapshot(pb)
        pb.clearContents()
        pb.setString("диктовка", forType: .string)
        TextInserter.restore(saved, to: pb)

        let restored = pb.string(forType: .string)
        print("saved items:", saved.count, "restored:", restored ?? "nil")
        print(restored == "исходный текст" ? "OK" : "FAIL")
    }
}
