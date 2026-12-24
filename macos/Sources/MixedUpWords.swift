import Foundation

/// Words recognition takes for another ordinary word, told apart by what the dictation is about.
/// "вмержити pull request" comes out as "обмежити pull request", which "heard as" can't fix:
/// "обмежити доступ" is just as real.
enum MixedUpWords {
    static func fix(_ text: String) -> String {
        guard matches(aboutMerging, text) else { return text }
        let result = NSMutableString(string: text)
        for match in limit.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let capital = result.substring(with: NSRange(location: match.range.location, length: 1)) == "О"
            result.replaceCharacters(in: match.range(at: 1), with: capital ? "Вмерж" : "вмерж")
        }
        return result as String
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let aboutMerging = expression("(?<!\\p{L})(?:p(?:ull|ool)[\\s-]|пул[\\s-]|реквест|гілк|merge|вмерж|змерж)")
    /// The verb and the participle ("обмежити", "обмежений"), not the noun ("обмеження"), and not
    /// when what follows is something one limits.
    private static let limit = expression("(?<!\\p{L})(обмеж)(?:и\\p{L}*|у[єю]\\p{L}*|ен(?:ий|а|о|і|е|ого|ої|их|им|ими|ому|у))(?!\\p{L})"
        + "(?!\\s+(?:\\p{L}+\\s+){0,2}(?:доступ|кількіст|час|запит|розмір|ширин|груп|прав|видиміст))")

    private static func expression(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }
}
