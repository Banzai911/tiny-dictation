import Foundation

/// Локальная правка известных склеек распознавания: работает до редактора и без сети.
///
/// Модель на 63 М параметров иногда сливает два коротких слова в одно, и фраза ломается:
/// вместо «посмотри, есть ли где бесплатно» приходит «посмотри, если где бесплатно».
/// Настоящее «если» остаётся в живых оборотах («если что», «если где-то»), поэтому правило
/// цепляется только за «если» + где/куда/когда без «-то» и «-нибудь».
enum TranscriptRepair {
    private static let gluedEstLi = try! NSRegularExpression(
        pattern: "(?<![\\p{L}-])([Ее])сли\\s+(?=(?:где|куда|когда)(?![\\p{L}-]))"
    )

    static func repair(_ text: String) -> String {
        guard text.contains("сли") else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return gluedEstLi.stringByReplacingMatches(
            in: text,
            range: range,
            withTemplate: "$1сть ли "
        )
    }
}
