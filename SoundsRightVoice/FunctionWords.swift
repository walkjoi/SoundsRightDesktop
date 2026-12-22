import Foundation

/// Gives "the", "a" and "to" the short forms American speech uses. Kokoro's
/// lexicon holds one form of each, so it reads "thee meeting" and "ay book";
/// Misaki, the text frontend Kokoro was trained with, picks by the next sound.
enum FunctionWords {
    private static let beforeConsonant = ["the": "xqztheweak", "to": "xqztoweak"]
    private static let beforeVowel = ["to": "xqztovowel"]
    private static let article = "xqzaweak"

    static let lexicon = [
        "xqztheweak": "ðə", "xqztoweak": "tə", "xqztovowel": "tʊ", "xqzaweak": "ɐ"
    ]

    private static let vowels = Set("AIOWYæɑɔəɛɜɪiuʊʌᵊᵻɐ")

    /// `text` with each such word replaced by the placeholder of its form.
    /// Whitespace is kept, so the tokens still match the written ones.
    /// `phonemes` returns how a single word is spoken, or nil.
    static func weakened(_ text: String, phonemes: (String) async -> String?) async -> String {
        // Pieces alternate between tokens and the whitespace around them.
        var pieces: [(text: Substring, isToken: Bool)] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let isToken = !text[cursor].isWhitespace
            let end = text[cursor...].firstIndex(where: { $0.isWhitespace == isToken }) ?? text.endIndex
            pieces.append((text[cursor..<end], isToken))
            cursor = end
        }

        var result = ""
        for (index, piece) in pieces.enumerated() {
            let lowered = piece.text.lowercased()
            // Punctuation after the word ("to,") makes it a different token,
            // and the full form is right before a pause.
            guard piece.isToken, ["the", "a", "to"].contains(lowered), index + 2 < pieces.count else {
                result += piece.text
                continue
            }
            let next = pieces[index + 2].text
            if lowered == "a" {
                // A capital A before another capital is a letter ("Plan A B").
                let isLetterName = piece.text == "A" && next.first?.isUppercase == true
                result += isLetterName ? String(piece.text) : article
                continue
            }
            guard let first = await phonemes(String(next))?.first(where: { $0.isLetter && $0 != "ˈ" && $0 != "ˌ" }) else {
                result += piece.text
                continue
            }
            let forms = vowels.contains(first) ? beforeVowel : beforeConsonant
            result += forms[lowered] ?? String(piece.text)
        }
        return result
    }
}
