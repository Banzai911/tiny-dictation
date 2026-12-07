import Foundation

/// Local fix for a known recognition glitch: runs before the cleanup and needs no network.
///
/// The 63M-parameter model sometimes merges two short Russian words, breaking the phrase:
/// "есть ли где" ("is there anywhere") arrives as "если где" ("if where").
/// A genuine "если" ("if") stays in common phrases, so the rule only matches
/// "если" + где/куда/когда without the "-то" and "-нибудь" suffixes.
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
