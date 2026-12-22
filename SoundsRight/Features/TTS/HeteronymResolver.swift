import Foundation
import NaturalLanguage

/// Picks the pronunciation of verb/noun heteronyms from their sentence.
enum HeteronymResolver {
    /// `text` with each heteronym replaced by the placeholder of the form its
    /// sentence calls for. Only letters inside a token change, so the result
    /// has the same whitespace-separated tokens as `text`. A word on its own
    /// has no sentence to decide from and is spoken in its noun or adjective
    /// form; `pronunciations(of:)` shows both.
    static func spokenText(for text: String) -> String {
        // Cheap exit: the tagger loads a model, and most lookups need none.
        guard containsHeteronym(text) else { return text }

        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        // Without this a fragment such as a heading can be tagged as another
        // language, which yields no word classes at all.
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)

        var result = ""
        var copied = text.startIndex
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .lexicalClass,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, range in
            let word = text[range].lowercased()
            guard Heteronyms.entries[word] != nil, isWholeWord(range, in: text) else { return true }
            let isVerb = tag == .verb && range != trimmedRange(of: text)
            result += text[copied..<range.lowerBound]
            result += Heteronyms.placeholder(for: word, isVerb: isVerb)
            copied = range.upperBound
            return true
        }
        return result + text[copied...]
    }

    /// Both labelled readings of a heteronym looked up on its own, or nil for
    /// any other word.
    static func pronunciations(of word: String) -> [String]? {
        guard let entry = Heteronyms.entries[word.lowercased()] else { return nil }
        return [
            "\(IPAFormatter.display(entry.other)) \(entry.otherLabel)",
            "\(IPAFormatter.display(entry.verb)) verb"
        ]
    }

    private static func containsHeteronym(_ text: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter }).contains { Heteronyms.entries[$0.lowercased()] != nil }
    }

    /// False for a part of a longer token ("record-breaking", "record's"),
    /// which the lexicon has to see whole.
    private static func isWholeWord(_ range: Range<String.Index>, in text: String) -> Bool {
        func joins(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || "-'’_".contains(character)
        }
        if range.lowerBound > text.startIndex, joins(text[text.index(before: range.lowerBound)]) { return false }
        if range.upperBound < text.endIndex, joins(text[range.upperBound]) { return false }
        return true
    }

    private static func trimmedRange(of text: String) -> Range<String.Index>? {
        guard let first = text.firstIndex(where: \.isLetter),
              let last = text.lastIndex(where: \.isLetter)
        else { return nil }
        return first..<text.index(after: last)
    }
}
