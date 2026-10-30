@testable import SymSpellSwift
import XCTest

final class SegmentationReferenceTests: XCTestCase {
    func testSingleCharacterWindowPreservesUnicodeAndPunctuation() {
        let engine = SymSpell()
        for word in ["é", "👩‍💻", "བོ", "!"] { engine.createDictionaryEntry(key: word, count: 1) }
        let input = "e\u{301}👩‍💻བོ!é"
        let expected = reference(input, engine: engine, maximumWordLength: 1, corpusSize: 4, maxEditDistance: 0)
        let actual = engine.wordSegmentation(input)
        XCTAssertEqual(actual.segmentedString, expected.segmentedString)
        XCTAssertEqual(actual.correctedString, expected.correctedString)
        XCTAssertEqual(actual.distanceSum, expected.distanceSum)
        XCTAssertEqual(actual.probabilityLogSum, expected.probabilityLogSum)
    }

    func testBackpointersMatchPreviousStringBuildingAlgorithm() {
        let dictionary = ["a", "b", "ab", "ba", "hello", "world", "!", ".", "é", "👩‍💻", "བོ"]
        var inputs = ["", "---", "helloworld!", "Hello world.", "helo world", "hello  world", " hello", "hello ",
                      "\thello\nworld", "a\u{A0}b", "e\u{301}👩‍💻བོ", "ﬃ-hello", String(repeating: "ab", count: 128)]
        var level = [""]
        for _ in 0..<4 {
            level = level.flatMap { prefix in ["a", "b", " ", "!"].map { prefix + $0 } }
            inputs.append(contentsOf: level)
        }

        for zeroCounts in [false, true] {
            let engine = SymSpell()
            var corpusSize = 0
            for (index, word) in dictionary.enumerated() {
                let count = zeroCounts ? 0 : index + 1
                engine.createDictionaryEntry(key: word, count: count)
                corpusSize += count
            }
            for distance in 0...2 {
                for input in inputs {
                    let expected = reference(input, engine: engine, maximumWordLength: 5,
                                             corpusSize: corpusSize, maxEditDistance: distance)
                    let actual = engine.wordSegmentation(input, maxEditDistance: distance)
                    XCTAssertEqual(actual.segmentedString, expected.segmentedString, input)
                    XCTAssertEqual(actual.correctedString, expected.correctedString, input)
                    XCTAssertEqual(actual.distanceSum, expected.distanceSum, input)
                    XCTAssertEqual(actual.probabilityLogSum, expected.probabilityLogSum, input)
                }
            }
        }
    }

    // Frozen string-building recurrence from before the backpointer rewrite.
    // It deliberately retains integer-offset traversal and full result strings.
    private func reference(_ text: String, engine: SymSpell, maximumWordLength: Int,
                           corpusSize: Int, maxEditDistance: Int) -> SymSpell.Segmentation {
        let input = text.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "-", with: "")
        guard !input.isEmpty else { return SymSpell.Segmentation() }
        let size = min(maximumWordLength, input.count)
        var compositions = [SymSpell.Segmentation](repeating: SymSpell.Segmentation(), count: size)
        var circularIndex = -1
        for start in 0..<input.count {
            for length in 1...min(input.count - start, maximumWordLength) {
                let lower = input.index(input.startIndex, offsetBy: start)
                let upper = input.index(input.startIndex, offsetBy: start + length)
                var substring = input[lower..<upper]
                var separatorLength = 0
                if substring.first?.isWhitespace == true {
                    substring.removeFirst()
                } else {
                    separatorLength = 1
                }
                let part = substring.replacingOccurrences(of: " ", with: "")
                var edits = substring.count - part.count
                let corrected: String
                let probability: Double
                if let match = engine.lookup(part.lowercased(), verbosity: .top, maxEditDistance: maxEditDistance).first {
                    corrected = part.first?.isUppercase == true
                        ? match.term.prefix(1).uppercased() + match.term.dropFirst() : match.term
                    edits += match.distance
                    probability = corpusSize > 0 ? log10(Double(match.count) / Double(corpusSize)) : -.infinity
                } else {
                    corrected = part
                    edits += part.count
                    probability = corpusSize > 0 ? log10(10 / (Double(corpusSize) * pow(10, Double(part.count)))) : -.infinity
                }
                let destination = (length + circularIndex) % size
                if start == 0 {
                    compositions[destination] = SymSpell.Segmentation(segmentedString: part, correctedString: corrected,
                                                                      distanceSum: edits, probabilityLogSum: probability)
                } else if length == maximumWordLength ||
                    ((compositions[circularIndex].distanceSum + edits == compositions[destination].distanceSum ||
                      compositions[circularIndex].distanceSum + separatorLength + edits == compositions[destination].distanceSum) &&
                     compositions[destination].probabilityLogSum < compositions[circularIndex].probabilityLogSum + probability) ||
                    compositions[circularIndex].distanceSum + separatorLength + edits < compositions[destination].distanceSum {
                    if corrected.count == 1 && corrected.first?.isPunctuation == true {
                        compositions[destination] = SymSpell.Segmentation(
                            segmentedString: compositions[circularIndex].segmentedString + part,
                            correctedString: compositions[circularIndex].correctedString + corrected,
                            distanceSum: compositions[circularIndex].distanceSum + edits,
                            probabilityLogSum: compositions[circularIndex].probabilityLogSum + probability)
                    } else {
                        compositions[destination] = SymSpell.Segmentation(
                            segmentedString: compositions[circularIndex].segmentedString + " " + part,
                            correctedString: compositions[circularIndex].correctedString + " " + corrected,
                            distanceSum: compositions[circularIndex].distanceSum + separatorLength + edits,
                            probabilityLogSum: compositions[circularIndex].probabilityLogSum + probability)
                    }
                }
            }
            circularIndex = (circularIndex + 1) % size
        }
        return compositions[circularIndex]
    }
}
