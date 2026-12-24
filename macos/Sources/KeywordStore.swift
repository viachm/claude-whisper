import Foundation

/// The keywords from Settings › Keywords, in `~/Library/Application Support/Claude Whisper/keywords.json`.
final class KeywordStore: ObservableObject {
    static let shared = KeywordStore()

    @Published var keywords: [Keyword] = [] { didSet { if keywords != oldValue { save() } } }
    private let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude Whisper/keywords.json")

    private init() {
        guard let data = try? Data(contentsOf: url) else { return }
        do {
            keywords = try JSONDecoder().decode([Keyword].self, from: data)
        } catch {
            Log.write("could not read \(url.path): \(error)")
        }
    }

    var words: [String] { keywords.map(\.word).filter { !$0.isEmpty } }

    /// Adds a keyword at the top; false when it is in the list already.
    func add(_ word: String) -> Bool {
        guard !keywords.contains(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame }) else { return false }
        keywords.insert(Keyword(word: word), at: 0)
        return true
    }

    func fix(_ text: String) -> String {
        let fixed = Keywords.fix(text, keywords)
        if fixed.count > 0 { Log.write("keywords: \(fixed.count) fixed") }
        return fixed.text
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(keywords).write(to: url, options: .atomic)
        } catch {
            Log.write("could not write \(url.path): \(error)")
        }
    }
}
