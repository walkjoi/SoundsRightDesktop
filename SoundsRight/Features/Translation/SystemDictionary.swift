import CoreServices
import Foundation

/// Definitions from the dictionary built into macOS. Nothing leaves the Mac.
///
/// The public API returns an entry as one line of text, so the structure is
/// recovered from the New Oxford American layout. An entry in any other layout
/// (the user can put another dictionary first in Dictionary.app) yields nil,
/// and the lookup falls back to plain translation.
enum SystemDictionary {
    static func entry(for word: String) -> DictionaryResult? {
        let range = CFRange(location: 0, length: (word as NSString).length)
        guard let text = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String? else {
            return nil
        }
        return parse(text, word: word)
    }

    // MARK: - Parsing

    /// Keeps the first senses of each part of speech: "run" has over sixty,
    /// and nobody reads past the first few in a floating panel.
    static func parse(_ text: String, word: String) -> DictionaryResult? {
        let body = cuttingAppendices(from: text)
        let headers = partOfSpeechHeaders(in: body)
        guard !headers.isEmpty else { return nil }

        var meanings: [DictionaryMeaning] = []
        for (index, header) in headers.enumerated() {
            let end = index + 1 < headers.count ? headers[index + 1].range.lowerBound : body.endIndex
            let section = String(body[header.range.upperBound..<end])
            for sense in senses(in: section).prefix(AppConstants.dictionarySensesPerPartOfSpeech) {
                meanings.append(DictionaryMeaning(partOfSpeech: header.name, definition: sense))
            }
        }
        guard !meanings.isEmpty else { return nil }
        return DictionaryResult(
            word: word,
            phonetics: [],
            meanings: Array(meanings.prefix(AppConstants.dictionaryMaxMeanings))
        )
    }

    /// Drops everything after the senses: idioms, derived words, etymology.
    private static func cuttingAppendices(from text: String) -> String {
        let end = ["PHRASES", "PHRASAL VERBS", "DERIVATIVES", "ORIGIN", "USAGE"]
            .compactMap { text.range(of: " \($0) ")?.lowerBound }
            .min()
        return String(text[..<(end ?? text.endIndex)])
    }

    private static let partsOfSpeech =
        "noun|verb|adjective|adverb|pronoun|preposition|conjunction|determiner|exclamation|abbreviation"

    /// A header stands after the pronunciation, a bracketed note or the end of
    /// a sentence. The first can also be glued to the headword ("rec·ordnoun").
    private static func partOfSpeechHeaders(in text: String) -> [(name: String, range: Range<String.Index>)] {
        func matches(_ pattern: String, in range: Range<String.Index>) -> [(String, Range<String.Index>)] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            return regex.matches(in: text, range: NSRange(range, in: text)).compactMap { match in
                Range(match.range(at: 1), in: text).map { (String(text[$0]), $0) }
            }
        }
        let whole = text.startIndex..<text.endIndex
        let separate = matches("(?<=[|.)?!] )(\(partsOfSpeech))(?= )", in: whole)
        // Before the first separate header only the headword can precede one:
        // "read verb (past ...)" or "record rec·ordnoun | ˈrekərd |".
        let headEnd = text.firstIndex(where: { "|([".contains($0) }) ?? text.endIndex
        let leading = matches("(?<=\\S )(\(partsOfSpeech)) *$", in: text.startIndex..<headEnd).first
            ?? matches("(?<=·\\p{L}{1,12}?)(\(partsOfSpeech)) *$", in: text.startIndex..<headEnd).first
        let all = ([leading].compactMap { $0 } + separate).sorted { $0.1.lowerBound < $1.1.lowerBound }
        return all.map { (name: $0.0, range: $0.1) }
    }

    private static func senses(in section: String) -> [String] {
        let text = droppingNotes(from: section, including: "|([")
        guard text.hasPrefix("1 ") else {
            return [definition(from: text)].compactMap { $0 }
        }
        // Numbers only count in order: "about 2 miles" is not a second sense
        // until the text has reached where 2 comes next, and then the rest of
        // the entry still reads correctly.
        var parts: [Substring] = []
        var rest = text.dropFirst(2)
        var number = 2
        while let next = rest.range(of: " \(number) ") {
            parts.append(rest[..<next.lowerBound])
            rest = rest[next.upperBound...]
            number += 1
        }
        parts.append(rest)
        return parts.compactMap { definition(from: String($0)) }
    }

    /// The definition alone: no grammar note, sub-senses or examples.
    private static func definition(from sense: String) -> String? {
        var text = droppingNotes(from: sense, including: "[")
        for end in [" • ", ": ", " | ", ". "] {
            if let range = text.range(of: end) { text = String(text[..<range.lowerBound]) }
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .:"))
        if let subject = subjects.first(where: { text.hasPrefix($0 + " ") }) {
            text = "(\(subject)) " + text.dropFirst(subject.count + 1)
        }
        // The same goes for where a sense is used ("US English a person's ...").
        if let region = text.range(of: "^[A-Za-z ]{1,30}? English(?= [a-z(])", options: .regularExpression) {
            text = "(\(text[region]))" + text[region.upperBound...]
        }
        return text.contains(where: \.isLetter) ? text : nil
    }

    /// Subject labels run straight into the definition ("Computing a method").
    private static let subjects = [
        "Computing", "Law", "Grammar", "Music", "Medicine", "Biology", "Physics", "Chemistry",
        "Mathematics", "Finance", "Baseball", "Billiards", "Cricket", "Botany", "Zoology", "Philosophy"
    ]

    /// Removes leading `| pronunciation |`, `(forms)` and `[grammar]` groups.
    private static func droppingNotes(from text: String, including openers: String) -> String {
        var rest = Substring(text).drop(while: { $0 == " " })
        while let opener = rest.first, openers.contains(opener) {
            guard let end = closingIndex(of: opener, in: rest) else { break }
            rest = rest[rest.index(after: end)...].drop(while: { $0 == " " })
        }
        return String(rest)
    }

    private static func closingIndex(of opener: Character, in text: Substring) -> Substring.Index? {
        if opener == "|" { return text.dropFirst().firstIndex(of: "|") }
        let closer: Character = opener == "(" ? ")" : "]"
        var depth = 0
        for index in text.indices {
            if text[index] == opener { depth += 1 }
            if text[index] == closer {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }
}
