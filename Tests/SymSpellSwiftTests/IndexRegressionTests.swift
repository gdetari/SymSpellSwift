@testable import SymSpellSwift
import XCTest

final class IndexRegressionTests: XCTestCase {
    func testPostingsPreserveOrderAcrossAdditions() {
        var index = DeleteIndex()
        for wordID in 0..<6000 {
            index.append(wordID, forHash: wordID % 7)
            index.append(wordID, forHash: 1000 + wordID % 31)
        }

        XCTAssertEqual(index.count, 38)
        XCTAssertTrue(Array(index[-1]).isEmpty)
        for hash in 0..<7 {
            XCTAssertEqual(Array(index[hash]), Array(stride(from: hash, to: 6000, by: 7)))
        }
        for hash in 0..<31 {
            XCTAssertEqual(Array(index[1000 + hash]), Array(stride(from: hash, to: 6000, by: 31)))
        }

        index.append(6000, forHash: 0)
        index.append(6000, forHash: -1)
        XCTAssertEqual(Array(index[0]), Array(stride(from: 0, to: 6000, by: 7)) + [6000])
        XCTAssertEqual(Array(index[-1]), [6000])
        XCTAssertEqual(index.count, 39)
    }

    func testPostingCopiesAndIteratorsSurviveGrowthAndWidening() {
        var index = DeleteIndex()
        for round in 0..<7 {
            for key in 0..<12000 where round <= key % 7 {
                index.append(round, forHash: key)
            }
        }
        let copy = index
        var iterator = index[6]
        index.append(99, forHash: 6)
        XCTAssertEqual(Array(iterator), Array(0..<7))
        for expected in 0..<7 { XCTAssertEqual(iterator.next(), expected) }
        XCTAssertNil(iterator.next())
        XCTAssertNil(iterator.next())

        if Int.bitWidth > 32 { index.append(Int.max, forHash: 12000) }
        for key in 0..<12000 {
            let expected = Array(0...key % 7)
            XCTAssertEqual(Array(copy[key]), expected)
            XCTAssertEqual(Array(index[key]), expected + (key == 6 ? [99] : []))
        }
        if Int.bitWidth > 32 { XCTAssertEqual(Array(index[12000]), [Int.max]) }
        XCTAssertTrue(Array(copy[12000]).isEmpty)
    }

    func testCompactIDsKeepTheirLargestValueAndDuplicates() {
        let limit = Int(UInt32.max >> 1)
        let ids = [0, 1, limit, limit, 7, limit]
        var index = DeleteIndex()
        for id in ids { index.append(id, forHash: 0) }
        XCTAssertEqual(Array(index[0]), ids)
    }

    func testPostingsDoNotTruncateLargeWordIDs() {
        guard Int.bitWidth > 32 else { return }
        let largeID = Int(UInt32.max) + 1
        var index = DeleteIndex()
        index.append(17, forHash: 2)
        let ids = [0, Int(UInt32.max >> 1), Int(UInt32.max >> 1) + 1, Int(UInt32.max), largeID]
        for wordID in ids { index.append(wordID, forHash: 1) }
        XCTAssertEqual(Array(index[1]), ids)
        XCTAssertEqual(Array(index[2]), [17])
        XCTAssertEqual(index.count, 2)
        index.append(2, forHash: 1)
        XCTAssertEqual(Array(index[1]), ids + [2])
    }

    func testLookupSeesWordsAndFrequencyUpdatesAfterLoading() throws {
        let engine = SymSpell(maxDictionaryEditDistance: 1, prefixLength: 3)
        try engine.createDictionary(from: "pipe pips")
        let entryCount = engine.entryCount
        engine.createDictionaryEntry(key: "pipe", count: 20)
        engine.createDictionaryEntry(key: "pips", count: 9)
        XCTAssertEqual(engine.entryCount, entryCount)
        engine.createDictionaryEntry(key: "pipy", count: 15)

        let matches = engine.lookup("pip", verbosity: .closest)
        XCTAssertEqual(matches.map(\.term), ["pipe", "pipy", "pips"])
        XCTAssertEqual(matches.map(\.count), [21, 15, 10])
        XCTAssertEqual(matches.map(\.distance), [1, 1, 1])
        XCTAssertEqual(engine.lookup("pip", verbosity: .top).first?.term, "pipe")
    }

    func testCompletionMatchesScalarPrefixScanAfterUpdates() async throws {
        var records: [(term: String, count: Int)] = [
            ("zebra", 7), ("éclair", 7), ("e\u{301}cole", 9), ("echo", 7),
            ("👩‍💻code", 8), ("👩artist", 8), ("བོད", 5), ("alpha", 7)
        ]
        let url = try temporaryDictionary(records.map { "\($0.term) \($0.count)" }.joined(separator: "\n"))
        let engine = SymSpell()
        try await engine.loadDictionary(from: url, termCount: records.count)
        let prefixes = ["", "e", "é", "e\u{301}", "👩", "👩‍", "👩‍💻", "བོ", "z", "zz", "word1", "\u{10FFFF}"]

        func checkCompletion() {
            for prefix in prefixes {
                let expected = records.enumerated()
                    .filter { $0.element.term.unicodeScalars.starts(with: prefix.unicodeScalars) }
                    .sorted {
                        $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count
                    }.map(\.element)
                let actual = engine.complete(prefix)
                XCTAssertEqual(actual.map { Array($0.term.unicodeScalars) }, expected.map { Array($0.term.unicodeScalars) }, prefix)
                XCTAssertEqual(actual.map(\.count), expected.map(\.count), prefix)
                XCTAssertEqual(actual.map(\.distance), expected.map { $0.term.count - prefix.count }, prefix)
            }
        }

        checkCompletion()
        engine.createDictionaryEntry(key: "echo", count: 10)
        records[3].count += 10
        engine.createDictionaryEntry(key: "epoch", count: 7)
        records.append(("epoch", 7))
        checkCompletion()

        // Canonically equal strings can have different scalar prefixes.
        engine.createDictionaryEntry(key: "e\u{301}clair", count: 2)
        records[1] = ("e\u{301}clair", 9)
        checkCompletion()

        for number in 0..<1100 {
            let word = "word\(number)"
            engine.createDictionaryEntry(key: word, count: 7)
            records.append((word, 7))
        }
        checkCompletion()
    }
}
