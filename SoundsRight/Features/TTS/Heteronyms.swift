import Foundation

/// English words whose pronunciation depends on whether they are a verb.
///
/// Kokoro's lexicon holds one pronunciation per spelling, so left alone it says
/// "please REC-ord the meeting". `HeteronymResolver` swaps such a word for the
/// placeholder of the right form before synthesis, and the helper registers
/// every placeholder as a custom lexicon entry. Compiled into both targets.
///
/// Phonemes use Misaki's American symbols, which is what Kokoro reads.
enum Heteronyms {
    struct Entry: Sendable, Equatable {
        let verb: String
        /// The noun or adjective.
        let other: String
        let otherLabel: String
    }

    static let entries: [String: Entry] = {
        var all = irregular
        for (word, verb, other, label) in regular {
            all[word] = Entry(verb: verb, other: other, otherLabel: label)
            // "records" splits the same way "record" does. Adjectives have no
            // plural, and a verb's -s form is then unambiguous.
            if label == "noun", all[word + "s"] == nil {
                all[word + "s"] = Entry(verb: addingS(to: verb), other: addingS(to: other), otherLabel: label)
            }
        }
        return all
    }()

    /// Placeholder spelling → phonemes, for the helper's custom lexicon.
    static let placeholderLexicon: [String: String] = {
        var lexicon: [String: String] = [:]
        for (word, entry) in entries {
            lexicon[placeholder(for: word, isVerb: true)] = entry.verb
            lexicon[placeholder(for: word, isVerb: false)] = entry.other
        }
        return lexicon
    }()

    /// Names the lexicon misreads, lowercased. Only ones with a settled
    /// pronunciation: "regex" and "SQL" have two and are left alone.
    static let technicalTerms: [String: String] = [
        "async": "ˈAsˌɪŋk",
        "github": "ɡˈɪthˌʌb",
        "json": "ʤˈAsən",
        "kubectl": "kjˈub kəntɹˈOl",
        "kubernetes": "kˌubəɹnˈɛTiz",
        "nginx": "ˈɛnʤən ˈɛks",
        "oauth": "ˈOˌɔθ",
        "postgresql": "pˈOstɡɹˌɛs kjˌu ˈɛl",
        "redis": "ɹˈɛdɪs",
        "sudo": "sˈudu",
        "yaml": "jˈæmᵊl"
    ]

    /// Letters only, so the text frontend keeps it as one ordinary word.
    static func placeholder(for word: String, isVerb: Bool) -> String {
        "xqz" + word + (isVerb ? "verbform" : "otherform")
    }

    /// The -s ending as English pronounces it after the word's last sound.
    static func addingS(to phonemes: String) -> String {
        guard let last = phonemes.last else { return phonemes }
        if "szʃʒʧʤ".contains(last) { return phonemes + "ᵻz" }
        if "ptkfθ".contains(last) { return phonemes + "s" }
        return phonemes + "z"
    }

    // MARK: - Table

    private static let irregular: [String: Entry] = [
        "live": Entry(verb: "lˈɪv", other: "lˈIv", otherLabel: "adjective"),
        "lives": Entry(verb: "lˈɪvz", other: "lˈIvz", otherLabel: "noun"),
        "close": Entry(verb: "klˈOz", other: "klˈOs", otherLabel: "adjective")
    ]

    private static let regular: [(String, String, String, String)] = [
        ("abuse", "əbjˈuz", "əbjˈus", "noun"),
        ("advocate", "ˈædvəkˌAt", "ˈædvəkət", "noun"),
        ("alternate", "ˈɔltəɹnˌAt", "ˈɔltəɹnət", "adjective"),
        ("associate", "əsˈOʃiˌAt", "əsˈOʃiət", "noun"),
        ("attribute", "ətɹˈɪbjut", "ˈætɹəbjˌut", "noun"),
        ("conduct", "kəndˈʌkt", "kˈɑndˌʌkt", "noun"),
        ("conflict", "kənflˈɪkt", "kˈɑnflˌɪkt", "noun"),
        ("contract", "kəntɹˈækt", "kˈɑntɹˌækt", "noun"),
        ("contrast", "kəntɹˈæst", "kˈɑntɹˌæst", "noun"),
        ("convert", "kənvˈɜɹt", "kˈɑnvˌɜɹt", "noun"),
        ("coordinate", "koˈɔɹdənˌAt", "koˈɔɹdənət", "noun"),
        ("decrease", "dəkɹˈis", "dˈikɹˌis", "noun"),
        ("delegate", "dˈɛləɡˌAt", "dˈɛləɡət", "noun"),
        ("deliberate", "dəlˈɪbəɹˌAt", "dəlˈɪbəɹət", "adjective"),
        ("desert", "dəzˈɜɹt", "dˈɛzəɹt", "noun"),
        ("duplicate", "dˈupləkˌAt", "dˈupləkət", "noun"),
        ("estimate", "ˈɛstəmˌAt", "ˈɛstəmət", "noun"),
        ("excuse", "ɪkskjˈuz", "ɪkskjˈus", "noun"),
        ("extract", "ɪkstɹˈækt", "ˈɛkstɹˌækt", "noun"),
        ("graduate", "ɡɹˈæʤuˌAt", "ɡɹˈæʤuət", "noun"),
        ("house", "hˈWz", "hˈWs", "noun"),
        ("increase", "ɪnkɹˈis", "ˈɪnkɹˌis", "noun"),
        ("insult", "ɪnsˈʌlt", "ˈɪnsˌʌlt", "noun"),
        ("moderate", "mˈɑdəɹˌAt", "mˈɑdəɹət", "adjective"),
        ("object", "əbʤˈɛkt", "ˈɑbʤəkt", "noun"),
        ("perfect", "pəɹfˈɛkt", "pˈɜɹfəkt", "adjective"),
        ("permit", "pəɹmˈɪt", "pˈɜɹmˌɪt", "noun"),
        ("present", "pɹəzˈɛnt", "pɹˈɛzᵊnt", "noun"),
        ("produce", "pɹədˈus", "pɹˈOdus", "noun"),
        ("progress", "pɹəɡɹˈɛs", "pɹˈɑɡɹˌɛs", "noun"),
        ("project", "pɹəʤˈɛkt", "pɹˈɑʤˌɛkt", "noun"),
        ("protest", "pɹətˈɛst", "pɹˈOtˌɛst", "noun"),
        ("rebel", "ɹəbˈɛl", "ɹˈɛbᵊl", "noun"),
        ("record", "ɹəkˈɔɹd", "ɹˈɛkəɹd", "noun"),
        ("refund", "ɹəfˈʌnd", "ɹˈifˌʌnd", "noun"),
        ("refuse", "ɹəfjˈuz", "ɹˈɛfjˌus", "noun"),
        ("reject", "ɹəʤˈɛkt", "ɹˈiʤˌɛkt", "noun"),
        ("separate", "sˈɛpəɹˌAt", "sˈɛpəɹət", "adjective"),
        ("subject", "səbʤˈɛkt", "sˈʌbʤˌɛkt", "noun"),
        ("suspect", "səspˈɛkt", "sˈʌspˌɛkt", "noun"),
        ("tear", "tˈɛɹ", "tˈɪɹ", "noun"),
        ("transfer", "tɹænsfˈɜɹ", "tɹˈænsfəɹ", "noun"),
        ("upgrade", "ʌpɡɹˈAd", "ˈʌpɡɹˌAd", "noun"),
        ("use", "jˈuz", "jˈus", "noun"),
        ("wind", "wˈInd", "wˈɪnd", "noun")
    ]
}
