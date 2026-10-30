@testable import SymSpellSwift
import XCTest

final class LookupReferenceTests: XCTestCase {
    private func words(alphabet: [String], maxLength: Int) -> [String] {
        var result = [""]
        var level = [""]
        for _ in 1...maxLength {
            level = level.flatMap { prefix in alphabet.map { prefix + $0 } }
            result.append(contentsOf: level)
        }
        return result
    }

    func testStringDistanceWrapperFastPathsAndUnicode() {
        for (source, target, expected) in [("", "", 0), ("", "abc", 3), ("abc", "", 3), ("same", "same", 0),
                                          ("CA", "ABC", 2), ("é", "e\u{301}", 0), ("👩‍💻é", "é👩‍💻", 1), ("", "བོ", 1)] {
            XCTAssertEqual(DistanceReference.distance(source, target), expected)
            XCTAssertEqual(source.distanceDamerauLevenshtein(between: target), expected)
        }
    }

    func testLookupMatchesExhaustiveDictionaryScan() {
        let inputs = words(alphabet: ["a", "b", "c"], maxLength: 5)
        let dictionary = inputs.enumerated().filter { $0.offset % 7 == 3 }.map(\.element)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [3, 4, 5, 6, 7])
    }

    func testUnicodeLookupMatchesDictionaryScan() {
        let inputs = words(alphabet: ["é", "👩‍💻", "བོ"], maxLength: 3)
        let dictionary = inputs.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [3, 7])
    }

    func testLookupBeyondDefaultPrefixMatchesDictionaryScan() {
        let inputs = words(alphabet: ["a", "b", "c"], maxLength: 5).map { "wxyz" + $0 }
        let dictionary = inputs.enumerated().filter { $0.offset % 7 == 3 }.map(\.element)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [7])
    }

    func testDistanceThreeLookupMatchesDictionaryScan() {
        let inputs = words(alphabet: ["a", "b", "c"], maxLength: 5)
        let dictionary = inputs.enumerated().filter { $0.offset % 7 == 3 }.map(\.element)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [4, 7], distanceLimit: 3)
    }

    func testJoiningGraphemesMatchDictionaryScan() {
        let fragments = words(alphabet: ["🇦", "🇧", "a", "\r", "\n", "\u{200D}", "\u{0600}"], maxLength: 3)
        var seen = Set<String>()
        let inputs = (["🇦x🇧", "🇦y🇧", "🇦x🇧z", "🇦y🇧z", "\rx\n", "\ry\n", "🇦🇧🇦x🇧a", "🇦x🇧🇦🇧a", "🇦🇧🇦y🇧a", "🇦y🇧🇦🇧a",
                       "a\r\u{200D}\nbcde", "aX\nbcde", "a\r\u{200D}\nb", "aX\nb"] +
                      ["", "abcdef"].flatMap { prefix in fragments.map { prefix + $0 } })
            .filter { seen.insert($0).inserted }
        let dictionary = inputs.enumerated().filter { $0.offset % 7 == 0 }.map(\.element)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [2, 3, 7], distanceLimit: 1)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [3, 4, 7], distanceLimit: 2)
        checkLookup(inputs: inputs, dictionary: dictionary, prefixes: [4, 7], distanceLimit: 3)
    }

    private func checkLookup(inputs: [String], dictionary: [String], prefixes: [Int], distanceLimit: Int = 2) {
        let references: [[SuggestItem]] = inputs.map { query in
            let candidates = dictionary.enumerated().map { index, word in
                SuggestItem(term: word, distance: DistanceReference.distance(query, word), count: index + 1)
            }
            return candidates.sorted { $0.distance == $1.distance ? $0.count > $1.count : $0.distance < $1.distance }
        }
        for prefix in prefixes {
            let engine = SymSpell(maxDictionaryEditDistance: distanceLimit, prefixLength: prefix)
            for (index, word) in dictionary.enumerated() { engine.createDictionaryEntry(key: word, count: index + 1) }
            for (index, query) in inputs.enumerated() {
                for limit in 0...distanceLimit {
                    let all = references[index].filter { $0.distance <= limit }
                    for verbosity in SymSpell.Verbosity.allCases {
                        let expected: [SuggestItem]
                        switch verbosity {
                        case .all: expected = all
                        case .closest: expected = all.filter { $0.distance == all.first?.distance }
                        case .top: expected = Array(all.prefix(1))
                        }
                        let actual = engine.lookup(query, verbosity: verbosity, maxEditDistance: limit)
                        XCTAssertEqual(actual, expected, "query=\(query), prefix=\(prefix), limit=\(limit), verbosity=\(verbosity)")
                    }
                }
            }
        }
    }
}
