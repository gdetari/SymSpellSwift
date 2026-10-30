// Deliberately a separate target with a normal import: @testable hides access-level bugs.
import SymSpellSwift
import XCTest

final class PublicAPITests: XCTestCase {
    func testSegmentationFieldsAreReadableByClients() {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 1)
        let result = engine.wordSegmentation("hello")
        XCTAssertEqual(result.segmentedString, "hello")
        XCTAssertEqual(result.correctedString, "hello")
        XCTAssertEqual(result.distanceSum, 0)
        XCTAssertEqual(result.probabilityLogSum, 0)
    }

    func testSuggestionValueEqualityAndOrder() throws {
        let engine = SymSpell()
        engine.createDictionaryEntry(key: "hello", count: 10)
        let first = try XCTUnwrap(engine.lookup("hello", verbosity: .top).first)
        var changed = first
        changed.distance += 1
        XCTAssertNotEqual(first, changed)
        XCTAssertTrue(first < changed)
        XCTAssertEqual(Set([first, first, changed]).count, 2)
    }

    func testLoaderErrorIsPublic() async {
        do {
            try await SymSpell().loadDictionary(from: URL(fileURLWithPath: "/unused"), termIndex: -1)
            XCTFail("Invalid columns must throw")
        } catch SymSpell.DictionaryError.invalidColumnIndices {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

}
