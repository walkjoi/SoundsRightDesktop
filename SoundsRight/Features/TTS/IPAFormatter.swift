import Foundation

/// Turns the phonemes Kokoro speaks from into the IPA a learner's dictionary
/// prints, so what the panel shows is what the voice says.
enum IPAFormatter {
    /// "ɹəkˈɔɹd" → "/rəˈkɔrd/".
    static func display(_ misaki: String) -> String {
        let words = misaki.split(separator: " ").map { spelledOut(movingStressToSyllableStart(String($0))) }
        return "/" + words.joined(separator: " ") + "/"
    }

    // MARK: - Stress

    /// Misaki marks stress right before the vowel; dictionaries mark it before
    /// the syllable. The syllable starts at the longest run of consonants that
    /// can begin an English word.
    private static func movingStressToSyllableStart(_ word: String) -> String {
        var output: [Character] = []
        for character in word {
            guard character == "ˈ" || character == "ˌ" else {
                output.append(character)
                continue
            }
            let runStart = output.lastIndex(where: { !consonants.contains($0) }).map { $0 + 1 } ?? 0
            // With no vowel before it, the whole run belongs to this syllable.
            var start = runStart
            if output[..<runStart].contains(where: vowels.contains) {
                while start < output.count, !isOnset(output[start...]) { start += 1 }
            }
            output.insert(character, at: start)
        }
        return String(output)
    }

    private static func isOnset(_ run: ArraySlice<Character>) -> Bool {
        run.count == 1 ? run.first != "ŋ" : clusters.contains(String(run))
    }

    private static let vowels = Set("AIOWYQæɑɔəɛɜɪiuʊʌᵊᵻoeaɐɒ")
    private static let consonants = Set("bdfhjklmnpstvwzðŋɡɹʃʒʤʧθTɾʔ")

    private static let clusters: Set<String> = {
        let plain = [
            "pl", "pɹ", "bl", "bɹ", "tɹ", "dɹ", "kl", "kɹ", "ɡl", "ɡɹ", "fl", "fɹ", "θɹ", "ʃɹ",
            "tw", "dw", "kw", "ɡw", "sw", "sp", "st", "sk", "sm", "sn", "sl",
            "spɹ", "stɹ", "skɹ", "spl", "skw"
        ]
        let withGlide = ["p", "b", "k", "f", "m", "v", "h", "sp", "sk"].map { $0 + "j" }
        return Set(plain + withGlide)
    }()

    // MARK: - Symbols

    private static func spelledOut(_ word: String) -> String {
        word.map { symbols[$0] ?? String($0) }.joined()
    }

    private static let symbols: [Character: String] = [
        "A": "eɪ", "I": "aɪ", "O": "oʊ", "W": "aʊ", "Y": "ɔɪ", "Q": "əʊ",
        "ʤ": "dʒ", "ʧ": "tʃ", "T": "ɾ", "ᵊ": "ə", "ᵻ": "ɪ", "ɹ": "r"
    ]
}
