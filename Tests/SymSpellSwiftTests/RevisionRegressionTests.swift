@testable import SymSpellSwift
import XCTest

final class RevisionRegressionTests: XCTestCase {
    func testJoiningRegionalIndicatorsAndCRLFAreOneEditApart() {
        for (word, query) in [("🇦x🇧", "🇦y🇧"), ("\rx\n", "\ry\n")] {
            let engine = SymSpell()
            engine.createDictionaryEntry(key: word, count: 10)
            XCTAssertEqual(word.distanceDamerauLevenshtein(between: query), 1)
            for mode in SymSpell.Verbosity.allCases {
                XCTAssertEqual(engine.lookup(query, verbosity: mode, maxEditDistance: 1),
                               [SuggestItem(term: word, distance: 1, count: 10)])
            }
        }
    }

    func testDeletionsPreserveOriginalGraphemeTokens() {
        let pairs = [("a\r\u{200D}\nbcde", "aX\nbcde"),
                     ("a\r\u{200D}\nb", "aX\nb"),
                     ("👩b\r\u{200D}\nक👩\r👩\u{FE0F}", "👩b🇧\u{200D}\u{200D}\nक👩\r👩\u{FE0F}")]
        for (word, query) in pairs {
            for (stored, input) in [(word, query), (query, word)] {
                for prefix in 3...10 {
                    let engine = SymSpell(prefixLength: prefix)
                    engine.createDictionaryEntry(key: stored, count: 10)
                    for mode in SymSpell.Verbosity.allCases {
                        XCTAssertEqual(engine.lookup(input, verbosity: mode),
                                       [SuggestItem(term: stored, distance: 2, count: 10)],
                                       "prefix=\(prefix), mode=\(mode)")
                    }
                }
            }
        }
    }

    func testUnicodeAndASCIIIndexKeysInteroperate() {
        let engine = SymSpell(prefixLength: 3)
        for word in ["Kabc", "e\u{301}clair", "🇦ab🇧", "hello"] {
            engine.createDictionaryEntry(key: word, count: 10)
        }
        for (query, word) in [("Kabx", "Kabc"), ("éclai", "e\u{301}clair"),
                              ("🇦xb🇧", "🇦ab🇧"), ("héllo", "hello")] {
            XCTAssertEqual(engine.lookup(query, verbosity: .top).first,
                           SuggestItem(term: word, distance: 1, count: 10))
        }
        XCTAssertEqual(engine.complete("Kab").map(\.term), ["Kabc"])
        XCTAssertEqual(engine.complete("e\u{301}cl").map(\.term), ["e\u{301}clair"])
    }

    func testNegativeEditLimitsMeanZeroEdits() {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 10)
        engine.createDictionaryEntry(key: "world", count: 5)
        for limit in [Int.min, -1] {
            for mode in SymSpell.Verbosity.allCases {
                XCTAssertEqual(engine.lookup("hello", verbosity: mode, maxEditDistance: limit),
                               engine.lookup("hello", verbosity: mode, maxEditDistance: 0))
                XCTAssertTrue(engine.lookup("helo", verbosity: mode, maxEditDistance: limit).isEmpty)
            }
            XCTAssertEqual(engine.lookupCompound("helo world", maxEditDistance: limit),
                           engine.lookupCompound("helo world", maxEditDistance: 0))
            let actual = engine.wordSegmentation("helloworld", maxEditDistance: limit)
            let expected = engine.wordSegmentation("helloworld", maxEditDistance: 0)
            XCTAssertEqual(actual.segmentedString, expected.segmentedString)
            XCTAssertEqual(actual.correctedString, expected.correctedString)
            XCTAssertEqual(actual.distanceSum, expected.distanceSum)
            XCTAssertEqual(actual.probabilityLogSum, expected.probabilityLogSum)
        }
    }

    func testInvalidLoaderArgumentsThrow() async throws {
        let url = try temporaryDictionary("hello world 10\n")
        for bigram in [false, true] {
            for (term, count, capacity) in [(-1, 1, 1), (0, -1, 1), (Int.max, 1, 1),
                                          (0, Int.max, 1), (0, 1, -1)] {
                let engine = SymSpell()
                do {
                    if bigram { try await engine.loadBigramDictionary(from: url, termIndex: term, countIndex: count, termCount: capacity) }
                    else { try await engine.loadDictionary(from: url, termIndex: term, countIndex: count, termCount: capacity) }
                    XCTFail("Expected invalid arguments to throw")
                } catch is SymSpell.DictionaryError {
                    XCTAssertEqual(engine.wordCount, 0)
                    XCTAssertEqual(engine.entryCount, 0)
                }
            }
        }
    }

    func testBigramReloadsMatchFreshDictionaryAndIgnoreNegativeCounts() async throws {
        let engine = SymSpell(), fresh = SymSpell()
        for instance in [engine, fresh] {
            instance.createDictionaryEntry(key: "hello", count: 10)
            instance.createDictionaryEntry(key: "world", count: 10)
        }
        try await engine.loadBigramDictionary(from: temporaryDictionary("other pair 1\n"), termCount: 1)
        let final = try temporaryDictionary("other pair 1000\ninvalid pair -1\n")
        try await engine.loadBigramDictionary(from: final, termCount: 2)
        try await fresh.loadBigramDictionary(from: final, termCount: 2)
        XCTAssertEqual(engine.lookupCompound("hellxworld"), fresh.lookupCompound("hellxworld"))
        XCTAssertEqual(engine.lookupCompound("hellxworld").first?.count, 5)
        try await engine.loadBigramDictionary(from: temporaryDictionary("other pair 0\nother pair 1000\n"), termCount: 1)
        XCTAssertEqual(engine.lookupCompound("hellxworld"), fresh.lookupCompound("hellxworld"))
    }

    func testSuggestionComparisonIsConsistentWithEquality() {
        let values = [SuggestItem(term: "x", distance: 0, count: 1),
                      SuggestItem(term: "x", distance: 1, count: 1),
                      SuggestItem(term: "x", distance: 0, count: 2),
                      SuggestItem(term: "y", distance: 0, count: 1),
                      SuggestItem(term: "é", distance: 0, count: 1),
                      SuggestItem(term: "e\u{301}", distance: 0, count: 1)]
        for a in values {
            for b in values {
                XCTAssertEqual(a == b, !(a < b) && !(b < a))
                if a == b { XCTAssertEqual(a.hashValue, b.hashValue) }
                for c in values where a < b && b < c { XCTAssertTrue(a < c) }
            }
        }
        XCTAssertEqual(Set(values).count, 5)
    }

    func testZeroDistanceDictionaryKeepsOnlyWholePrefixes() {
        let engine = SymSpell(maxDictionaryEditDistance: 0)
        engine.createDictionaryEntry(key: "abcdefg", count: 10)
        XCTAssertEqual(engine.entryCount, 1)
        XCTAssertEqual(engine.lookup("abcdefg", verbosity: .top).first?.count, 10)
        XCTAssertTrue(engine.lookup("abcdef", verbosity: .all).isEmpty)
        XCTAssertEqual(engine.complete("abcdef").map(\.term), ["abcdefg"])
    }
}
