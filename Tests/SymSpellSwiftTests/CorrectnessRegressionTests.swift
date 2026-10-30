@testable import SymSpellSwift
import XCTest

final class CorrectnessRegressionTests: XCTestCase {
    func testTranspositionAcrossPrefixBoundary() {
        for (prefix, word, query) in [(7, "algorithm", "alxorihtm"), (3, "abbaa", "aaaba")] {
            let engine = SymSpell(maxDictionaryEditDistance: 2, prefixLength: prefix)
            engine.createDictionaryEntry(key: word, count: 7)
            for verbosity in SymSpell.Verbosity.allCases {
                let results = engine.lookup(query, verbosity: verbosity)
                XCTAssertEqual(results.map(\.term), [word], "prefix=\(prefix), verbosity=\(verbosity)")
                XCTAssertEqual(results.first?.distance, 2)
                XCTAssertEqual(results.first?.count, 7)
            }
        }
    }

    func testMergingShorterDictionaryPreservesExistingLongWords() async throws {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 10)
        try await engine.loadDictionary(from: temporaryDictionary("cat 1\n"))
        XCTAssertEqual(engine.wordCount, 2)
        XCTAssertEqual(engine.lookup("hello", verbosity: .top, maxEditDistance: 0).first?.count, 10)
        XCTAssertEqual(engine.lookup("hell", verbosity: .top).first?.term, "hello")
    }

    func testReloadingAndEmptyLoadsPreserveMaximumWordLength() async throws {
        let engine = SymSpell()
        let dictionary = try temporaryDictionary("hello 10\ncat 1\n")
        try await engine.loadDictionary(from: dictionary)
        let entries = engine.entryCount
        try await engine.loadDictionary(from: dictionary)
        try await engine.loadDictionary(from: temporaryDictionary(""))
        XCTAssertEqual(engine.lookup("hello", verbosity: .top, maxEditDistance: 0).first?.count, 20)
        XCTAssertEqual(engine.wordSegmentation("hello").correctedString, "hello")
        XCTAssertEqual(engine.entryCount, entries)
    }

    func testFailedLoadPreservesExistingWords() async throws {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 10)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try await engine.loadDictionary(from: missing)
            XCTFail("Loading a missing file must throw")
        } catch {
            XCTAssertEqual(engine.lookup("hello", verbosity: .top, maxEditDistance: 0).first?.count, 10)
        }
    }

    func testCompletionDistanceUsesWordLength() {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 100)
        engine.createDictionaryEntry(key: "help", count: 1)
        let results = engine.complete("he")
        XCTAssertEqual(results.map(\.term), ["hello", "help"])
        XCTAssertEqual(results.map(\.distance), [3, 2])
        XCTAssertEqual(results.map(\.count), [100, 1])
        XCTAssertEqual(engine.complete("hello").first?.distance, 0)
    }

    func testSuggestionEqualityIncludesAllFields() {
        let first = SuggestItem(term: "hello", distance: 0, count: 1)
        let same = first
        let updated = SuggestItem(term: "hello", distance: 2, count: 100)
        XCTAssertEqual(first, same)
        XCTAssertEqual(first.hashValue, same.hashValue)
        XCTAssertNotEqual(first, updated)
        XCTAssertEqual(Set([first, same, updated]).count, 2)
        var counts = [first: 1]
        counts[same] = 2
        counts[updated] = 3
        XCTAssertEqual(counts.count, 2)
        XCTAssertEqual(counts[first], 2)
    }

    func testEmptyAndNormalizedEmptySegmentation() {
        for populated in [false, true] {
            let engine = SymSpell()
            if populated { engine.createDictionaryEntry(key: "hello", count: 1) }
            for input in ["", "---"] {
                let result = engine.wordSegmentation(input)
                XCTAssertEqual(result.segmentedString, "")
                XCTAssertEqual(result.correctedString, "")
                XCTAssertEqual(result.distanceSum, 0)
                XCTAssertEqual(result.probabilityLogSum, 0)
            }
        }
    }

    func testSegmentationWithoutDictionaryPreservesNormalizedInput() {
        for emptyWord in [false, true] {
            let engine = SymSpell()
            if emptyWord { engine.createDictionaryEntry(key: "", count: 1) }
            let result = engine.wordSegmentation("abc def")
            XCTAssertEqual(result.segmentedString, "abc def")
            XCTAssertEqual(result.correctedString, "abc def")
            XCTAssertEqual(result.distanceSum, 6)
            XCTAssertEqual(result.probabilityLogSum, -.infinity)
        }
    }

    func testZeroCorpusCompoundAndSegmentation() {
        let engine = SymSpell()
        let unknown = engine.lookupCompound("hello")
        XCTAssertEqual(unknown.first?.term, "hello")
        XCTAssertEqual(unknown.first?.count, 0)
        XCTAssertEqual(unknown.first?.distance, 0)
        XCTAssertEqual(engine.lookupCompound("").first?.term, "")
        engine.createDictionaryEntry(key: "hello", count: 0)
        XCTAssertEqual(engine.lookupCompound("helo").first?.term, "hello")
        XCTAssertEqual(engine.lookupCompound("helo").first?.count, 0)
        let segmented = engine.wordSegmentation("hello")
        XCTAssertEqual(segmented.correctedString, "hello")
        XCTAssertEqual(segmented.distanceSum, 0)
        XCTAssertEqual(segmented.probabilityLogSum, -.infinity)
    }

    func testCountsSaturateWithoutLosingWords() {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: Int.max)
        engine.createDictionaryEntry(key: "hello", count: 1)
        engine.createDictionaryEntry(key: "world", count: 10)
        XCTAssertEqual(engine.wordCount, 2)
        XCTAssertEqual(engine.lookup("hello", verbosity: .top).first?.count, Int.max)
        XCTAssertEqual(engine.lookup("world", verbosity: .top).first?.count, 10)
        XCTAssertEqual(engine.lookupCompound("hello").first?.count, Int.max)
        XCTAssertEqual(engine.wordSegmentation("hello").probabilityLogSum, 0)
        engine.createDictionaryEntry(key: "ignored", count: -1)
        XCTAssertEqual(engine.wordCount, 2)
    }

    func testCompoundFrequencyEstimatesAndBigramBoostsSaturate() async throws {
        let engine = SymSpell()
        for word in ["the", "cat", "thecatx"] { engine.createDictionaryEntry(key: word, count: Int.max) }
        // Exercises converting a rounded Double(Int.max) back to an integer.
        XCTAssertEqual(engine.lookupCompound("thecat").first?.count, Int.max)
        try await engine.loadBigramDictionary(from: temporaryDictionary("the cat \(Int.max)\n"))
        // The exact split's frequency boost must not overflow Int.max + 2.
        XCTAssertEqual(engine.lookupCompound("thecat").first?.count, Int.max)
    }

    func testFrequencyUpdatesAfterDictionaryGrowthReachLookupAndCompletion() {
        let engine = SymSpell(maxDictionaryEditDistance: 1, prefixLength: 3)
        engine.createDictionaryEntry(key: "pipe", count: 5)
        engine.createDictionaryEntry(key: "pips", count: 10)
        for index in 0..<256 { engine.createDictionaryEntry(key: "word\(index)", count: 1) }
        let entries = engine.entryCount

        engine.createDictionaryEntry(key: "pipe", count: 20)
        XCTAssertEqual(engine.wordCount, 258)
        XCTAssertEqual(engine.entryCount, entries)
        let suggestions = engine.lookup("pip", verbosity: .all)
        XCTAssertEqual(suggestions.map(\.term), ["pipe", "pips"])
        XCTAssertEqual(suggestions.map(\.count), [25, 10])
        XCTAssertEqual(suggestions.map(\.distance), [1, 1])
        XCTAssertEqual(engine.complete("pi").map(\.count), [25, 10])
    }

    func testCanonicalWordUpdatesPreserveLatestSpellingAndLength() throws {
        let engine = SymSpell()
        let composed = "café"
        let decomposed = "cafe\u{301}"
        engine.createDictionaryEntry(key: composed, count: 2)
        let entries = engine.entryCount
        engine.createDictionaryEntry(key: decomposed, count: 3)

        XCTAssertEqual(engine.wordCount, 1)
        XCTAssertEqual(engine.entryCount, entries)
        XCTAssertEqual(engine.lookup(composed, verbosity: .top).first?.count, 5)
        let correction = try XCTUnwrap(engine.lookup("caf", verbosity: .top).first)
        XCTAssertEqual(correction.term.unicodeScalars.map(\.value), decomposed.unicodeScalars.map(\.value))
        XCTAssertEqual(correction.distance, 1)
        XCTAssertEqual(correction.count, 5)
        XCTAssertEqual(engine.complete(decomposed).first?.distance, 0)
    }

    func testUnknownCompoundFrequencyRetainsIntegerEstimate() {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 100)
        let single = engine.lookupCompound("x", maxEditDistance: 0).first
        let multiple = engine.lookupCompound("xy", maxEditDistance: 0).first
        XCTAssertEqual(single?.term, "x")
        XCTAssertEqual(single?.count, 1)
        XCTAssertEqual(multiple?.term, "xy")
        XCTAssertEqual(multiple?.count, 0)
    }

    func testSegmentationAttachesPunctuationWithoutAddingDistance() {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 10)
        engine.createDictionaryEntry(key: "world", count: 20)
        engine.createDictionaryEntry(key: "!", count: 1)
        let result = engine.wordSegmentation("helloworld!")
        XCTAssertEqual(result.segmentedString, "hello world!")
        XCTAssertEqual(result.correctedString, "hello world!")
        XCTAssertEqual(result.distanceSum, 1)
        let probability = log10(10.0 / 31) + log10(20.0 / 31) + log10(1.0 / 31)
        XCTAssertEqual(result.probabilityLogSum, probability, accuracy: 1e-12)
    }
}
