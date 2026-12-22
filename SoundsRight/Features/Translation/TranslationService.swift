import Foundation

actor TranslationService {
    /// Pure token inspection — nonisolated so callers can also use it
    /// synchronously to derive cache keys.
    nonisolated func dictionaryLookupCandidate(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let components = trimmed.split(whereSeparator: \.isWhitespace)
        guard components.count == 1, let token = components.first else { return nil }

        let candidate = token.trimmingCharacters(in: .punctuationCharacters)
        guard !candidate.isEmpty else { return nil }
        return candidate
    }

    /// Looks `word` up in the macOS dictionary. On this actor because the first
    /// lookup opens the dictionary, which is too slow for the main one.
    func lookupDictionaryEntry(for word: String) throws -> DictionaryResult {
        guard let entry = SystemDictionary.entry(for: word) else {
            throw TranslationError.failed("No dictionary entry found for \"\(word)\".")
        }
        return entry
    }
}
