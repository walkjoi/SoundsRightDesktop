import XCTest
@testable import SoundsRight

final class PronunciationTests: XCTestCase {

    // MARK: - Heteronyms

    private func form(of word: String, in sentence: String) -> String? {
        let spoken = HeteronymResolver.spokenText(for: sentence)
        if spoken.contains(Heteronyms.placeholder(for: word, isVerb: true)) { return "verb" }
        if spoken.contains(Heteronyms.placeholder(for: word, isVerb: false)) { return "other" }
        return nil
    }

    func testSentenceDecidesTheForm() {
        XCTAssertEqual(form(of: "record", in: "Please record the meeting."), "verb")
        XCTAssertEqual(form(of: "record", in: "She broke the world record."), "other")
        XCTAssertEqual(form(of: "object", in: "I object to that plan."), "verb")
        XCTAssertEqual(form(of: "object", in: "Pick up the object."), "other")
        XCTAssertEqual(form(of: "close", in: "Please close the door."), "verb")
        XCTAssertEqual(form(of: "live", in: "It was a live broadcast."), "other")
    }

    func testBothFormsInOneSentence() {
        let spoken = HeteronymResolver.spokenText(for: "They record every record.")
        XCTAssertTrue(spoken.contains(Heteronyms.placeholder(for: "record", isVerb: true)))
        XCTAssertTrue(spoken.contains(Heteronyms.placeholder(for: "record", isVerb: false)))
    }

    /// Word highlighting pairs spoken tokens with written ones by position.
    func testTokensAndPunctuationSurvive() {
        let text = "Well, record it —\n  then  \"present\" the results."
        let spoken = HeteronymResolver.spokenText(for: text)
        XCTAssertEqual(spoken.split(whereSeparator: \.isWhitespace).count, text.split(whereSeparator: \.isWhitespace).count)
        XCTAssertTrue(spoken.hasPrefix("Well, "))
        XCTAssertTrue(spoken.hasSuffix(" the results."))
    }

    func testOtherTextIsUntouched() {
        for text in ["The quick brown fox.", "a record-breaking run", "the record's end", "recording", ""] {
            XCTAssertEqual(HeteronymResolver.spokenText(for: text), text)
        }
    }

    func testIsolatedWordShowsBothReadings() {
        XCTAssertEqual(HeteronymResolver.pronunciations(of: "Record"), ["/ˈrɛkərd/ noun", "/rəˈkɔrd/ verb"])
        XCTAssertNil(HeteronymResolver.pronunciations(of: "squander"))
    }

    func testEndingFollowsTheLastSound() {
        XCTAssertEqual(Heteronyms.entries["uses"]?.verb, "jˈuzᵻz")
        XCTAssertEqual(Heteronyms.entries["records"]?.other, "ɹˈɛkəɹdz")
        XCTAssertEqual(Heteronyms.entries["conflicts"]?.verb, "kənflˈɪkts")
        XCTAssertNil(Heteronyms.entries["perfects"], "adjectives have no plural")
    }

    // MARK: - IPA

    func testStressMovesToTheSyllableStart() {
        XCTAssertEqual(IPAFormatter.display("skwˈɑndəɹ"), "/ˈskwɑndər/")
        XCTAssertEqual(IPAFormatter.display("kwˈɔɹəm"), "/ˈkwɔrəm/")
        XCTAssertEqual(IPAFormatter.display("əbˈɪs"), "/əˈbɪs/")
        XCTAssertEqual(IPAFormatter.display("ətɹˈɪbjut"), "/əˈtrɪbjut/")
        XCTAssertEqual(IPAFormatter.display("səbʤˈɛkt"), "/səbˈdʒɛkt/")
        XCTAssertEqual(IPAFormatter.display("ˈæpᵊl"), "/ˈæpəl/")
    }

    func testDiphthongsAreSpelledOut() {
        XCTAssertEqual(IPAFormatter.display("fˈAlˌOvəɹ"), "/ˈfeɪˌloʊvər/")
        XCTAssertEqual(IPAFormatter.display("ˈA ˈI"), "/ˈeɪ ˈaɪ/")
    }
}

/// Entries are real output of the New Oxford American Dictionary, shortened.
final class SystemDictionaryTests: XCTestCase {

    private func parse(_ text: String, _ word: String) -> [String] {
        SystemDictionary.parse(text, word: word)?.meanings.map { "\($0.partOfSpeech): \($0.definition)" } ?? []
    }

    func testSingleSense() {
        XCTAssertEqual(
            parse("quorum quo·rum | ˈkwôrəm | noun (plural quorums | ˈkwôrəmz |) the minimum number of members of an assembly. ORIGIN late Middle English: used in a noun phrase.", "quorum"),
            ["noun: the minimum number of members of an assembly"]
        )
    }

    func testNumberedSensesDropExamplesAndSubsenses() {
        XCTAssertEqual(
            parse("run | rən | verb (runs) (, running | ˈrəniNG |) (past; ran | ran |) 1 [no object] move at a speed faster than a walk: the dog ran across the road. • run as a sport: I run every morning. 2 [no object] (of a bus) go: buses run daily. 3 [with object] manage: run a shop. noun 1 an act of running: a run.", "run"),
            ["verb: move at a speed faster than a walk", "verb: (of a bus) go", "noun: an act of running"]
        )
    }

    func testHeaderGluedToHeadword() {
        XCTAssertEqual(
            parse("record rec·ordnoun | ˈrekərd | 1 a thing constituting evidence about the past: keep a record. verb | rəˈkôrd | [with object] 1 set down in writing: they record it.", "record"),
            ["noun: a thing constituting evidence about the past", "verb: set down in writing"]
        )
    }

    func testHeaderBeforePronunciation() {
        XCTAssertEqual(
            parse("read verb (past and past participle read | red |) [with object] | rēd | 1 look at and comprehend the meaning of (written matter): a book.", "reads"),
            ["verb: look at and comprehend the meaning of (written matter)"]
        )
    }

    func testSubjectLabelIsSetApart() {
        XCTAssertEqual(
            parse("failover fail·o·ver | ˈfālˌōvər | noun Computing a method of protecting computer systems from failure: failover mode. ", "failover"),
            ["noun: (Computing) a method of protecting computer systems from failure"]
        )
    }

    func testRegionLabelIsSetApart() {
        XCTAssertEqual(
            parse("skill | skil | noun the ability to do something well: skill. verb mainly South Asian English train (a worker) to do a task: skilled.", "skill"),
            ["noun: the ability to do something well", "verb: (mainly South Asian English) train (a worker) to do a task"]
        )
    }

    /// The panel then shows the plain translation instead.
    func testUnknownLayoutsAreRejected() {
        XCTAssertNil(SystemDictionary.parse("Marriott, J. Willard | ˈmerēät | (1900–1985), US businessman.", word: "Marriott"))
        XCTAssertNil(SystemDictionary.parse("跑 pǎo 动词", word: "跑"))
        XCTAssertNil(SystemDictionary.parse("", word: ""))
    }
}
