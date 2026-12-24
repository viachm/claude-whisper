import Foundation

/// How alike two words sound, whichever alphabet each is written in: "кубернейтіс" is close to
/// "Kubernetes", although they share no letter. Only for names of some length; short words all
/// sound like something.
enum SoundAlike {
    /// The sounds of a word, one letter each. S, Z and C stand for sh, zh and ch.
    static func sounds(_ word: String) -> [UInt8] {
        var latin = word.lowercased()
        for (letters, sound) in digraphs { latin = latin.replacingOccurrences(of: letters, with: sound) }
        var result: [UInt8] = []
        for character in latin {
            for sound in (letters[character] ?? (character.isASCII && character.isLetter ? String(character) : "")).utf8
            where result.last != sound { result.append(sound) }
        }
        return result
    }

    /// The sounds of a word as spoken, and without each case ending it may have ("докусайна", "докусайн").
    static func forms(_ word: String) -> [[UInt8]] {
        let lower = word.lowercased()
        return [sounds(lower)] + endings.filter { lower.hasSuffix($0) && lower.count - $0.count >= 4 }
            .map { sounds(String(lower.dropLast($0.count))) }
    }

    /// 0 for the same sounds, 1 for nothing in common. Vowels, and consonants that are easily taken
    /// for each other, count half.
    static func distance(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 1 }
        var row = [0]
        for sound in b { row.append(row.last! + gap(sound)) }
        for x in a {
            var next = [row[0] + gap(x)]
            for (j, y) in b.enumerated() { next.append(min(row[j] + swap(x, y), row[j + 1] + gap(x), next[j] + gap(y))) }
            row = next
        }
        return min(1, Double(row.last!) / Double(2 * b.count))
    }

    // Costs in halves.
    private static func gap(_ sound: UInt8) -> Int { kind[Int(sound)] == 1 ? 1 : 2 }
    private static func swap(_ a: UInt8, _ b: UInt8) -> Int {
        a == b ? 0 : kind[Int(a)] != 0 && kind[Int(a)] == kind[Int(b)] ? 1 : 2
    }

    /// Sounds of one kind are easily taken for each other; the first kind is the vowels.
    private static let kind: [UInt8] = {
        var kind = [UInt8](repeating: 0, count: 256)
        for (index, sounds) in ["aeiouj", "gkh", "vf", "bp", "dt", "szSZC", "mn", "lr"].enumerated() {
            for sound in sounds.utf8 { kind[Int(sound)] = UInt8(index + 1) }
        }
        return kind
    }()

    private static let digraphs = [("sh", "ш"), ("ch", "ч"), ("zh", "ж"), ("ph", "ф"), ("th", "т"), ("ck", "к"), ("kh", "х"), ("qu", "кв")]

    private static let letters: [Character: String] = [
        "w": "v", "y": "i", "x": "ks", "c": "k", "q": "k",
        "а": "a", "б": "b", "в": "v", "г": "g", "ґ": "g", "д": "d", "е": "e", "є": "je", "ж": "Z", "з": "z", "и": "i",
        "і": "i", "ї": "ji", "й": "j", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s",
        "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "C", "ш": "S", "щ": "S", "ь": "", "ю": "ju", "я": "ja",
        "ы": "i", "э": "e", "ъ": "", "ё": "jo",
    ]

    private static let endings = ["ами", "ові", "ом", "ою", "ів", "ах", "ам", "а", "у", "і", "и", "е", "ю", "я"]
}
