import Foundation

/// A name or term that dictation should get right, and what recognition writes when it doesn't.
struct Keyword: Codable, Identifiable, Equatable {
    var id = UUID()
    var word: String
    /// Comma-separated, as typed in Settings. A trailing * stands for any ending ("докусайн*" also
    /// takes "докусайном").
    var heardAs = ""

    var variants: [String] {
        heardAs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "*" }
    }
}

/// What keywords do to a dictation. Kept free of AppKit so it can be tested alone.
enum Keywords {
    /// How many words are handed to recognition as hints; the first ones in the list win.
    static let hintLimit = 50

    /// A git branch name made of the keywords. Claude Code gives its voice recognition the project's
    /// branch name as a hint, and has no setting for words of one's own. Each word is kept free of
    /// capitals inside it ("Docusign"), so that it isn't taken for two words; `fix` puts them back.
    /// The words are grouped with slashes because git keeps each part of a branch name as a file name,
    /// which holds 255 bytes; a longer one breaks every git command in the workspace. Nil when there
    /// is nothing to hint.
    static func hintBranch(_ keywords: [Keyword]) -> String? {
        var seen = Set<String>(), words: [String] = [], bytes = 0
        for keyword in keywords {
            for part in keyword.word.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where part.count > 2 && part.utf8.count <= 60 {
                // The whole name is a path too, so it stays well below the 1024 bytes of one.
                guard words.count < hintLimit, bytes + part.utf8.count < 800, seen.insert(part.lowercased()).inserted else { continue }
                bytes += part.utf8.count + 1
                words.append(withoutInnerCapitals(part))
            }
        }
        guard !words.isEmpty else { return nil }
        return stride(from: 0, to: words.count, by: 4)
            .map { words[$0..<min($0 + 4, words.count)].joined(separator: "-") }.joined(separator: "/")
    }

    private static func withoutInnerCapitals(_ word: Substring) -> String {
        guard let small = word.firstIndex(where: \.isLowercase) else { return String(word) }
        return word[..<small] + word[small...].lowercased()
    }

    /// The text with every "heard as" variant replaced by its keyword, and how many were. A keyword
    /// with capitals or digits inside a word ("DocuSign", "RFC02") also fixes its own capitalization;
    /// others don't, since "Link" may well be the ordinary word "link".
    static func fix(_ text: String, _ keywords: [Keyword]) -> (text: String, count: Int) {
        var rules: [(pattern: String, word: String)] = []
        for keyword in keywords where !keyword.word.isEmpty {
            for variant in keyword.variants { rules.append((variant, keyword.word)) }
            if hasDistinctSpelling(keyword.word) { rules.append((keyword.word, keyword.word)) }
        }
        let heard = replaceVariants(text, rules)
        let alike = replaceSoundAlikes(heard.text, keywords)
        return (alike.text, heard.count + alike.count)
    }

    private static func replaceVariants(_ text: String, _ variants: [(pattern: String, word: String)]) -> (text: String, count: Int) {
        var rules = variants
        guard !rules.isEmpty else { return (text, 0) }
        // The longest first, so "power form link" is not taken for "power form". One pass over the
        // text, so a replacement is never replaced again.
        rules.sort { $0.pattern.count > $1.pattern.count }
        let pattern = "(?<![\\p{L}\\p{N}_@/])(?:" + rules.map { "(\(expression($0.pattern)))" }.joined(separator: "|")
            + ")(?![\\p{L}\\p{N}_@/]|\\.\\p{L})"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return (text, 0) }
        var result = "", end = text.startIndex, count = 0
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let rule = rules.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }) else { continue }
            if text[range] != rules[rule].word { count += 1 }
            result += text[end..<range.lowerBound] + rules[rule].word
            end = range.upperBound
        }
        return (result + text[end...], count)
    }

    /// The text with words that only sound like a keyword replaced too ("кубернейтіс" by "Kubernetes"):
    /// recognition misspells a rare name differently each time, more ways than "heard as" can list.
    /// Only for one-word names with a capital, long enough that ordinary words don't sound like them.
    private static func replaceSoundAlikes(_ text: String, _ keywords: [Keyword]) -> (text: String, count: Int) {
        let names = keywords.map(\.word).filter { $0.first?.isUppercase == true && $0.allSatisfy(\.isLetter) }
            .map { (word: $0, lower: $0.lowercased(), sounds: SoundAlike.sounds($0)) }.filter { $0.sounds.count >= 7 }
        guard !names.isEmpty else { return (text, 0) }
        let known = Set(keywords.flatMap { $0.word.lowercased().split { !$0.isLetter }.map(String.init) })

        func name(for spoken: String) -> String? {
            let parts = spoken.lowercased().split(separator: "-").map(String.init)
            // Part of a name or a name with an ending ("signal" and SignalR, "envelopes") is meant as it is.
            guard !parts.contains(where: { part in known.contains(part) || names.contains { part.hasPrefix($0.lower) || parts.count == 1 && $0.lower.hasPrefix(part) } })
            else { return nil }
            let forms = SoundAlike.forms(parts.joined())
            var best: (word: String, distance: Double)?
            for name in names {
                let distance = forms.map { SoundAlike.distance($0, name.sounds) }.min() ?? 1
                if distance < (name.sounds.count > 7 ? 0.2 : 0.15) && distance < best?.distance ?? 1 { best = (name.word, distance) }
            }
            return best?.word
        }

        var result = "", end = text.startIndex, count = 0
        for match in spokenWord.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text) else { continue }
            // "кубер-нетіс" as one word first, then each part of "кубернетіс-кластер" by itself.
            let parts = text[whole].split(separator: "-")
            for part in parts.count == 2 && name(for: String(text[whole])) != nil ? [text[whole]] : parts {
                guard let word = name(for: String(part)) else { continue }
                result += text[end..<part.startIndex] + word
                end = part.endIndex
                count += 1
            }
        }
        return (result + text[end...], count)
    }

    /// A word, with the hyphens in it; not part of an address, a path or an identifier.
    private static let spokenWord = try! NSRegularExpression(
        pattern: "(?<![\\p{L}\\p{N}_@/.-])\\p{L}[\\p{L}'’ʼ]*(?:-\\p{L}[\\p{L}'’ʼ]*)*(?![\\p{L}\\p{N}_@/-]|\\.\\p{L})")

    /// Recognition puts a space or a hyphen between the parts of a word as it likes, so they match each other.
    private static func expression(_ variant: String) -> String {
        let anyEnding = variant.hasSuffix("*")
        let parts = (anyEnding ? String(variant.dropLast()) : variant).split { $0.isWhitespace || $0 == "-" }
        return parts.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s-]+")
            + (anyEnding ? "[\\p{L}\\p{M}'’ʼ]*" : "")
    }

    private static func hasDistinctSpelling(_ word: String) -> Bool {
        word.split { !$0.isLetter && !$0.isNumber }.contains { part in
            part.dropFirst().contains { $0.isUppercase || $0.isNumber }
        }
    }
}
