import Foundation

struct TranslationResult: Sendable {
    let translated: String
}

struct DictionaryResult: Sendable {
    let word: String
    let phonetics: [String]
    let meanings: [DictionaryMeaning]
}

struct DictionaryMeaning: Sendable, Identifiable {
    let id = UUID()
    let partOfSpeech: String
    let definition: String
    let translatedDefinition: String?

    init(partOfSpeech: String, definition: String, translatedDefinition: String? = nil) {
        self.partOfSpeech = partOfSpeech
        self.definition = definition
        self.translatedDefinition = translatedDefinition
    }
}

enum TranslationError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message):
            return message
        }
    }
}
