@testable import SymSpellSwift
import XCTest

final class OptimizationRegressionTests: XCTestCase {
    private func assertEqual(_ actual: [SuggestItem], _ expected: [SuggestItem], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.map { $0.term.unicodeScalars.map(\.value) }, expected.map { $0.term.unicodeScalars.map(\.value) }, file: file, line: line)
        XCTAssertEqual(actual.map(\.distance), expected.map(\.distance), file: file, line: line)
        XCTAssertEqual(actual.map(\.count), expected.map(\.count), file: file, line: line)
    }

    func testCompletionAtEveryScalarBoundary() {
        let terms = ["", "a", "inter", "intermediate", "inter\u{301}pret", "abcdefg\u{301}tail",
                     "abcdef👩‍💻tail", "abcd🇦🇧🇨tail", "abcde\u{0600}x", "abcdefक्‍षtail", "éclair", "e\u{301}cole", "བོད་"]
        var prefixes = Set(["", "missing", "interm", "abcdefg", "abcdef👩"])
        for term in terms {
            for index in term.unicodeScalars.indices { prefixes.insert(String(term.unicodeScalars[..<index])) }
            prefixes.insert(term)
        }
        for prefixLength in [3, 4, 7, 9] {
            for distance in 0...min(3, prefixLength - 1) {
                let engine = SymSpell(maxDictionaryEditDistance: distance, prefixLength: prefixLength)
                let records = terms.enumerated().map { (term: $0.element, count: $0.offset % 5) }
                for record in records { engine.createDictionaryEntry(key: record.term, count: record.count) }
                for prefix in prefixes {
                    let expected = records.enumerated()
                        .filter { $0.element.term.unicodeScalars.starts(with: prefix.unicodeScalars) }
                        .sorted { $0.element.count == $1.element.count ? $0.offset < $1.offset : $0.element.count > $1.element.count }
                        .map { SuggestItem(term: $0.element.term, distance: $0.element.term.count - prefix.count, count: $0.element.count) }
                    assertEqual(engine.complete(prefix), expected)
                }
            }
        }
    }

    func testDefaultRowFastPathMatchesGenericParsing() async throws {
        let text = "hello 10\nfoo  2\n bar 3\nonlyword\nplus +4\nzero 0\nminus -2\nextra 1 2\n7 seven\néclair 9\ne\u{301}cole 2\na\tb 4\nx \(Int.max)\ny \(Int.max)0\n"
        let url = try temporaryDictionary(text)
        for (termIndex, countIndex) in [(0, 1), (1, 0), (1, 2), (0, 2)] {
            let actual = SymSpell(), expected = SymSpell()
            try await actual.loadDictionary(from: url, termIndex: termIndex, countIndex: countIndex, termCount: 20)
            let columns = max(termIndex, countIndex) + 1
            for try await line in url.lines {
                let fields = line.split(separator: " ", maxSplits: columns - 1)
                if fields.count == columns, let count = Int(fields[countIndex]) {
                    expected.createDictionaryEntry(key: String(fields[termIndex]), count: count)
                }
            }
            assertEqual(actual.complete(""), expected.complete(""))
            XCTAssertEqual(actual.entryCount, expected.entryCount)
        }
    }

    func testBulkScratchResetForLargePrefixes() async throws {
        let word = "abcdefghijklmnopqrstuvwxyz012345"
        let url = try temporaryDictionary("\(word) 10\nend 2\n")
        let actual = SymSpell(prefixLength: 32), expected = SymSpell(prefixLength: 32)
        try await actual.loadDictionary(from: url, termCount: 2)
        expected.createDictionaryEntry(key: word, count: 10)
        expected.createDictionaryEntry(key: "end", count: 2)
        assertEqual(actual.complete(""), expected.complete(""))
        XCTAssertEqual(actual.entryCount, expected.entryCount)
        assertEqual(actual.lookup(String(word.dropLast()), verbosity: .all), expected.lookup(String(word.dropLast()), verbosity: .all))
    }

    func testPostingViewsSurvivePromotionAndWidening() {
        guard Int.bitWidth > 32 else { return }
        var index = DeleteIndex()
        index.append(0, forHash: 1)
        let single = index[1]
        index.append(17, forHash: 1)
        let multiple = index[1]
        index.append(Int(UInt32.max) + 1, forHash: 1)
        XCTAssertEqual(Array(single), [0])
        XCTAssertEqual(Array(multiple), [0, 17])
        XCTAssertEqual(Array(index[1]), [0, 17, Int(UInt32.max) + 1])
    }
}
