@testable import SymSpellSwift
import XCTest

final class LinearSpaceDistanceTests: XCTestCase {
    func testMatchesReferenceExhaustively() {
        var inputs = [[Character]()]
        var level = [[Character]()]
        for _ in 0..<5 {
            level = level.flatMap { prefix in Array("abc").map { prefix + [$0] } }
            inputs.append(contentsOf: level)
        }
        var linear = LinearSpaceDamerauLevenshtein()
        for source in inputs {
            for target in inputs {
                XCTAssertEqual(linear.compare(source, target), DistanceReference.distance(source, target),
                               "\(String(source)) -> \(String(target))")
            }
        }
    }

    func testUnrestrictedTranspositionsAndUnicode() {
        let pairs = [("CA", "ABC", 2), ("ABC", "CA", 2), ("kitten", "sitting", 3),
                     ("é", "e\u{301}", 0), ("K", "K", 0),
                     ("👩‍💻é", "é👩‍💻", 1), ("🇦x🇧", "🇦y🇧", 1),
                     ("a\r\u{200D}\nbcde", "aX\nbcde", 2)]
        var worker = LinearSpaceDamerauLevenshtein()
        for (source, target, expected) in pairs {
            XCTAssertEqual(worker.compare(Array(source), Array(target)), expected)
            XCTAssertEqual(worker.compare(Array(target), Array(source)), expected)
        }
    }

    func testReusedBuffersAcrossDimensionsAndEmptyInputs() {
        let pairs = [("", ""), ("", "abc"), ("abc", ""),
                     (String(repeating: "ab", count: 128), String(repeating: "ba", count: 10)),
                     ("short", "ports"), ("aaaa", "bbbb"), ("é👩‍💻བོ", "བོ👩‍💻é")]
        var worker = LinearSpaceDamerauLevenshtein()
        for _ in 0..<3 {
            for (source, target) in pairs {
                let a = Array(source), b = Array(target)
                let expected = DistanceReference.distance(a, b)
                XCTAssertEqual(worker.compare(a, b), expected)
                XCTAssertEqual(worker.compare(b, a), expected)
            }
        }
    }

    func testLongInputsAndLargeObservedAlphabet() {
        let distinct = (0..<300).map { Character(UnicodeScalar(0x4E00 + $0)!) }
        var permuted = distinct
        permuted.swapAt(1, 2)
        permuted.swapAt(297, 298)
        XCTAssertEqual(LinearSpaceDamerauLevenshtein.distance(distinct, permuted), 2)
        let repeated = Array(String(repeating: "a", count: 3_000))
        XCTAssertEqual(LinearSpaceDamerauLevenshtein.distance(repeated + ["b"], repeated + ["c"]), 1)
    }

    func testVariedUnicodeSequencesMatchReference() {
        let alphabet = Array("abéK👩‍💻🇦\r\n") + [Character("\u{200D}"), Character("\u{0600}"), Character("e\u{301}")]
        var seed: UInt64 = 0xD157A
        func next(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(upper))
        }
        var linear = LinearSpaceDamerauLevenshtein()
        for _ in 0..<2_000 {
            let source = (0..<next(49)).map { _ in alphabet[next(alphabet.count)] }
            let target = (0..<next(49)).map { _ in alphabet[next(alphabet.count)] }
            XCTAssertEqual(linear.compare(source, target), DistanceReference.distance(source, target))
        }
    }
}
