//
// SymSpell.swift
// SymSpellSwift
//
// Created by Gabor Detari gabor@detari.dev
// Copyright (c) 2024 Gabor Detari. All rights reserved.
//

import Foundation

public class SymSpell {
    /// .top: Top suggestion with the highest term frequency of the suggestions of smallest edit distance found.
    /// .closest: All suggestions of smallest edit distance found, suggestions ordered by term frequency.
    /// .all: All suggestions within maxEditDistance, suggestions ordered by edit distance , then by term frequency (slower, no early termination).
    public enum Verbosity: CaseIterable {
        case top, closest, all
    }
    
    public enum DictionaryError: Error {
        case invalidColumnIndices, invalidTermCount
    }

    public struct Segmentation {
        public var segmentedString = ""
        public var correctedString = ""
        public var distanceSum = 0
        public var probabilityLogSum = 0.0
    }
    
    public var wordCount: Int { words.count }
    public var entryCount: Int { deletes.count }

    /// Maximum edit distance for dictionary precalculation.
    let maxDictionaryEditDistance: Int
    /// Length of prefix, from which deletes are generated.
    let prefixLength: Int

    private typealias WordID = Int

    private struct WordRecord {
        var term: String
        var count: Int
        let length: Int
    }

    private struct DeleteScratch {
        var seen = Set<String>()
        var pending = [String]()
    }

    private enum DeleteCandidate: Hashable {
        case text(Substring), tokens([Character])

        var length: Int {
            switch self {
            case let .text(text): return text.count
            case let .tokens(tokens): return tokens.count
            }
        }

        var indexKey: Int {
            switch self {
            case let .text(text): return text.hashValue
            // Merged keys may add candidates; exact distance rejects false positives.
            // The visited set keeps the original tokens separate when expanding them.
            case let .tokens(tokens): return String(tokens).hashValue
            }
        }

        func forEachDelete(_ visit: (Self) -> Void) {
            func deletes<C: RangeReplaceableCollection>(_ value: C, wrap: (C) -> Self) {
                for index in value.indices {
                    var deleted = value
                    deleted.removeSubrange(index..<value.index(after: index))
                    visit(wrap(deleted))
                }
            }
            switch self {
            case let .text(text): deletes(text, wrap: Self.text)
            case let .tokens(tokens): deletes(tokens, wrap: Self.tokens)
            }
        }
    }

    private struct SegmentationScore {
        var distance = 0
        var probabilityLog = 0.0
    }

    private struct SegmentationLink {
        var previousEnd = 0
        var correctedPart = ""
        var addsSpace = false
    }

    // IDs are stable array positions, including when a word's frequency is updated.
    private var deletes = DeleteIndex()
    private var words = [WordRecord]()
    private var wordIDs = [String: WordID]()

    private var bigrams = [String: Int]()
    private var bigramCountMin = Int.max

    private let separator: Character = " "

    private var maxDictionaryWordLength: Int = 0
    private var totalCorpusWords = 0

    /// Create a new instanc of SymSpell.
    /// - Parameters:
    ///   - maxDictionaryEditDistance: Maximum edit distance for doing lookups.
    ///   - prefixLength: The length of word prefixes used for spell checking.
    public init(maxDictionaryEditDistance: Int = 2, prefixLength: Int = 7) {
        precondition(maxDictionaryEditDistance >= 0, "maxDictionaryEditDistance must be non-negative")
        precondition(prefixLength > 1 && prefixLength > maxDictionaryEditDistance, "Invalid prefixLength")

        self.maxDictionaryEditDistance = maxDictionaryEditDistance
        self.prefixLength = prefixLength
    }

    /// Load two-word frequencies, replacing existing pairs. Negative counts are ignored.
    /// Invalid columns or negative capacity hints throw `DictionaryError`.
    /// - Parameters:
    ///   - from: The url of the file.
    ///   - termIndex:The column position of the word.
    ///   - countIndex: The column position of the frequency count.
    public func loadBigramDictionary(from url: URL, termIndex: Int = 0, countIndex: Int = 2, termCount: Int = 64000) async throws {
        guard termIndex >= 0, termIndex < Int.max - 1, countIndex >= 0, countIndex < Int.max else {
            throw DictionaryError.invalidColumnIndices
        }
        guard termCount >= 0 else { throw DictionaryError.invalidTermCount }
        let columns = max(termIndex + 1, countIndex) + 1
        var capacity = termCount
        var minimumChanged = false
        defer { if minimumChanged { bigramCountMin = bigrams.values.min() ?? Int.max } }
        for try await line in url.lines {
            let fields = line.split(separator: separator, maxSplits: columns - 1)
            guard fields.count == columns, let count = Int(fields[countIndex]), count >= 0 else { continue }
            if capacity > 0 { bigrams.reserveCapacity(capacity); capacity = 0 }
            let key = String(fields[termIndex] + " " + fields[termIndex + 1])
            if let previous = bigrams.updateValue(count, forKey: key), previous == bigramCountMin, count > previous {
                minimumChanged = true
            }
            bigramCountMin = min(bigramCountMin, count)
        }
    }

    /// Load word/frequency pairs, merging with existing entries. Negative counts are ignored.
    /// - Parameters:
    ///   - termIndex: Zero-based word column.
    ///   - countIndex: Zero-based frequency column.
    ///   - termCount: Capacity hint; zero skips reservation.
    /// - Throws: `DictionaryError` for invalid columns or negative capacity hints, or a read error.
    public func loadDictionary(from url: URL, termIndex: Int = 0, countIndex: Int = 1, termCount: Int = 64000) async throws {
        guard termIndex >= 0, termIndex < Int.max, countIndex >= 0, countIndex < Int.max else {
            throw DictionaryError.invalidColumnIndices
        }
        guard termCount >= 0 else { throw DictionaryError.invalidTermCount }
        let lastColumn = max(termIndex, countIndex)
        var capacity = termCount
        var scratch = DeleteScratch()
        for try await line in url.lines {
            guard let entry = parseEntry(line, termIndex: termIndex, countIndex: countIndex, lastColumn: lastColumn),
                  entry.count >= 0 else { continue }
            if capacity > 0 {
                deletes.reserveCapacity(capacity)
                words.reserveCapacity(capacity)
                wordIDs.reserveCapacity(capacity)
                capacity = 0
            }
            createDictionaryEntry(key: String(entry.term), count: entry.count, scratch: &scratch)
        }
    }

    private func parseEntry(_ line: String, termIndex: Int, countIndex: Int, lastColumn: Int) -> (term: Substring, count: Int)? {
        if termIndex == 0, countIndex == 1,
           let space = line.firstIndex(of: separator), space != line.startIndex,
           let count = Int(line[line.index(after: space)...]) {
            return (line[..<space], count)
        }
        let fields = line.split(separator: separator, maxSplits: lastColumn)
        guard fields.count == lastColumn + 1, let count = Int(fields[countIndex]) else { return nil }
        return (fields[termIndex], count)
    }

    /// Create a dictionary from a file containing plain text.
    /// Merges with any dictionary data already loaded.
    /// - Parameters:
    ///   - from: The url of the file.
    public func createDictionary(from url: URL) throws {
        let content = try String(contentsOf: url, encoding: .utf8)
        try createDictionary(from: content)
    }

    /// Create a dictionary from a string containing plain text.
    /// Merges with any dictionary data already loaded.
    /// - Parameters:
    ///   - from: The string containing the words.
    public func createDictionary(from string: String) throws {
        var scratch = DeleteScratch()
        string.enumerateLines { line, _ in
            line.enumerateSubstrings(in: line.startIndex..<line.endIndex, options: .byWords) { word, _, _, _ in
                if let word { self.createDictionaryEntry(key: word, count: 1, scratch: &scratch) }
            }
        }
    }

    /// Find suggested spellings for a given input word.
    /// - Parameters:
    ///   - input: The word being spell checked.
    ///   - verbosity: The value controlling the quantity/closeness of the retuned suggestions.
    ///   - maxEditDistance: The maximum edit distance. Negative values use zero.
    /// - Returns: Array of `SuggestItem` representing suggested correct spellings for the input word, sorted by edit distance, and secondarily by count frequency.
    public func lookup(_ input: String, verbosity: Verbosity, maxEditDistance: Int? = nil) -> [SuggestItem] {
        let allowedDistance = normalizedEditDistance(maxEditDistance)
        let inputLength = input.count
        guard inputLength - allowedDistance <= maxDictionaryWordLength else { return [] }

        var suggestions = [SuggestItem]()
        let exactMatchID = wordIDs[input]
        if let wordID = exactMatchID {
            suggestions.append(SuggestItem(term: input, distance: 0, count: words[wordID].count))
            if verbosity != .all { return suggestions }
        }
        guard allowedDistance > 0 else { return suggestions }

        // Exact .top/.closest and distance-zero lookups return before this allocation.
        var comparer = LinearSpaceDamerauLevenshtein()
        let inputCharacters = Array(input)
        var consideredDeletes = Set<DeleteCandidate>()
        var consideredWords = Set<WordID>()
        if let wordID = exactMatchID { consideredWords.insert(wordID) }

        let simpleInput = isPrintableASCII(input)
        var bestDistance = allowedDistance
        let inputPrefixLength = min(inputLength, prefixLength)
        var candidates: [DeleteCandidate] = [simpleInput
            ? .text(input.prefix(inputPrefixLength))
            : .tokens(Array(inputCharacters.prefix(inputPrefixLength)))]
        var candidateIndex = 0
        var levelEnd = candidates.count
        var deleteDistance = 0

        while candidateIndex < candidates.count {
            if candidateIndex == levelEnd {
                deleteDistance += 1
                levelEnd = candidates.count
            }
            let candidate = candidates[candidateIndex]
            candidateIndex += 1
            let candidateLength = candidate.length
            if deleteDistance > bestDistance { break }

            for wordID in deletes[candidate.indexKey] {
                // Reject repeats before reading or inspecting the word again. Words are
                // marked only after candidate-specific pruning has allowed a comparison.
                if consideredWords.contains(wordID) { continue }
                let word = words[wordID]
                if abs(word.length - inputLength) > bestDistance { continue }
                if case let .text(text) = candidate {
                    if word.length < candidateLength || (word.length == candidateLength && text != word.term) { continue }
                    let prefixCount = min(word.length, prefixLength)
                    if prefixCount > inputPrefixLength, prefixCount - candidateLength > bestDistance { continue }
                }

                let distance: Int
                if simpleInput && candidateLength == 0 {
                    distance = max(inputLength, word.length)
                } else if simpleInput && word.length == 1 {
                    distance = inputCharacters.contains(word.term.first!) ? inputLength - 1 : inputLength
                } else {
                    if simpleInput && !hasCompatibleSuffix(input, characters: inputCharacters, suggestion: word,
                                                          candidateLength: candidateLength, maxEditDistance: allowedDistance) { continue }
                    distance = comparer.compare(inputCharacters, Array(word.term))
                }

                consideredWords.insert(wordID)
                guard distance <= bestDistance else { continue }
                let suggestion = SuggestItem(term: word.term, distance: distance, count: word.count)

                switch verbosity {
                case .top:
                    if let current = suggestions.first {
                        guard distance < bestDistance || word.count > current.count else { continue }
                        suggestions[0] = suggestion
                    } else { suggestions.append(suggestion) }
                    bestDistance = distance
                case .closest:
                    if distance < bestDistance { suggestions.removeAll() }
                    bestDistance = distance
                    suggestions.append(suggestion)
                case .all:
                    suggestions.append(suggestion)
                }
            }

            if deleteDistance < bestDistance {
                candidate.forEachDelete { delete in
                    if consideredDeletes.insert(delete).inserted { candidates.append(delete) }
                }
            }
        }

        // Preserve search order when scores tie; public Comparable also orders by term.
        if suggestions.count > 1 {
            suggestions.sort { $0.distance == $1.distance ? $0.count > $1.count : $0.distance < $1.distance }
        }
        return suggestions
    }

    private func hasCompatibleSuffix(_ input: String, characters: [Character], suggestion: WordRecord,
                                     candidateLength: Int, maxEditDistance: Int) -> Bool {
        guard candidateLength == prefixLength - maxEditDistance else { return true }
        let suffixLength = min(characters.count, suggestion.length) - prefixLength
        guard suffixLength > 0 else { return true }

        // The first suffix character can transpose across the prefix boundary.
        // Only the characters after it must already match exactly.
        if suffixLength > 1, !input.hasSuffix(suggestion.term.suffix(suffixLength - 1)) { return false }
        let inputBoundary = characters.count - suffixLength
        let suggestionBoundary = suggestion.term.index(suggestion.term.endIndex, offsetBy: -suffixLength)
        let boundaryCharacter = suggestion.term[suggestionBoundary]
        if characters[inputBoundary] == boundaryCharacter { return true }
        return characters[inputBoundary - 1] == boundaryCharacter &&
            characters[inputBoundary] == suggestion.term[suggestion.term.index(before: suggestionBoundary)]
    }

    /// Find suggested spellings for a multi-word input string (supports word splitting/merging).
    /// - Parameters:
    ///   - input: The string being spell checked.
    ///   - maxEditDistance: The maximum edit distance. Negative values use zero.
    /// - Returns: Array of `SuggestItem`  representing suggested correct spellings for the input string.
    public func lookupCompound(_ input: String, maxEditDistance: Int? = nil) -> [SuggestItem] {
        let maxEditDistance = normalizedEditDistance(maxEditDistance)
        let terms = parseWords(input)
        // Zero-frequency entries still participate in correction, but carry no probability mass.
        let corpusSize = Double(max(totalCorpusWords, 1))
        var parts = [SuggestItem]()
        var previousWasMerged = false

        for (index, term) in terms.enumerated() {
            let termLength = term.count
            let original = lookup(term, verbosity: .top, maxEditDistance: maxEditDistance).first

            if index > 0, !previousWasMerged, let previous = parts.last,
               var merged = lookup(terms[index - 1] + term, verbosity: .top, maxEditDistance: maxEditDistance).first {
                let current = original ?? unknownSuggestion(for: term, length: termLength, maxEditDistance: maxEditDistance)
                let separateDistance = previous.distance + current.distance
                let mergedDistance = merged.distance + 1
                if mergedDistance < separateDistance ||
                   (mergedDistance == separateDistance && Double(merged.count) > Double(previous.count) / corpusSize * Double(current.count)) {
                    merged.distance = mergedDistance
                    parts[parts.count - 1] = merged
                    previousWasMerged = true
                    continue
                }
            }
            previousWasMerged = false

            if let original, original.distance == 0 || termLength == 1 {
                parts.append(original)
                continue
            }

            let split = bestSplit(for: term, length: termLength, original: original,
                                  maxEditDistance: maxEditDistance, corpusSize: corpusSize)
            parts.append(split ?? unknownSuggestion(for: term, length: termLength, maxEditDistance: maxEditDistance))
        }

        let corrected = parts.lazy.map(\.term).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        var count = Double(totalCorpusWords)
        for part in parts { count *= Double(part.count) / corpusSize }
        return [SuggestItem(term: corrected, distance: input.distanceDamerauLevenshtein(between: corrected),
                            count: clampedCount(count))]
    }

    private func bestSplit(for term: String, length: Int, original: SuggestItem?,
                           maxEditDistance: Int, corpusSize: Double) -> SuggestItem? {
        guard length > 1 else { return original }
        var best = original
        let characters = Array(term)

        for splitIndex in term.indices.dropFirst() {
            let firstPart = String(term[..<splitIndex])
            let secondPart = String(term[splitIndex...])
            guard let first = lookup(firstPart, verbosity: .top, maxEditDistance: maxEditDistance).first,
                  let second = lookup(secondPart, verbosity: .top, maxEditDistance: maxEditDistance).first else { continue }

            let splitTerm = first.term + " " + second.term
            let distance = LinearSpaceDamerauLevenshtein.distance(characters, Array(splitTerm))
            if let best, distance > best.distance { continue }

            let count: Int
            if let bigramCount = bigrams[splitTerm] {
                if first.term + second.term == term {
                    count = max(bigramCount, addingCounts(original?.count ?? max(first.count, second.count), 2))
                } else if let original, first.term == original.term || second.term == original.term {
                    count = max(bigramCount, addingCounts(original.count, 1))
                } else {
                    count = bigramCount
                }
            } else {
                count = min(bigramCountMin, clampedCount(Double(first.count) / corpusSize * Double(second.count)))
            }

            // Keep the first candidate on an exact score tie, just as lookup does.
            if let best, distance == best.distance && count <= best.count { continue }
            best = SuggestItem(term: splitTerm, distance: distance, count: count)
        }
        return best
    }

    private func unknownSuggestion(for term: String, length: Int, maxEditDistance: Int) -> SuggestItem {
        // The existing integer estimate, 10 / 10^length, truncates to zero beyond one character.
        let count: Int
        switch length {
        case 0: count = 10
        case 1: count = 1
        default: count = 0
        }
        return SuggestItem(term: term, distance: maxEditDistance + 1, count: count)
    }

    /// Divides a string into words by inserting missing spaces at the appropriate positions.
    /// Misspelled words are corrected and do not affect segmentation, existing spaces are allowed and considered for optimum segmentation.
    /// Empty normalized input returns an empty result. Without dictionary words, normalized input
    /// is returned unchanged, with one distance unit per non-whitespace character and log probability -infinity.
    /// - Parameters:
    ///   - input:
    ///   - maxEditDistance: Negative values use zero; values above the dictionary limit are capped.
    /// - Returns: A `Segmentation` struct, containing:
    ///    - the segmented string,
    ///    - the segmented and spelling corrected string,
    ///    - the Edit distance sum between input string and corrected string,
    ///    - the Sum of word occurence probabilities in log scale (a measure of how common and probable the corrected segmentation is).

    public func wordSegmentation(_ input: String, maxEditDistance: Int = 0) -> Segmentation {
        let maxEditDistance = normalizedEditDistance(maxEditDistance)
        // Normalize ligatures and replace hyphens
        let input = input.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "\u{002D}", with: "")
        guard !input.isEmpty else { return Segmentation() }
        guard maxDictionaryWordLength > 0 else {
            return Segmentation(segmentedString: input, correctedString: input,
                                distanceSum: input.lazy.filter { !$0.isWhitespace }.count,
                                probabilityLogSum: -.infinity)
        }

        let hasSpaces = input.utf8.contains(32)
        var boundaries = Array(input.indices)
        boundaries.append(input.endIndex)
        let inputLength = boundaries.count - 1
        let arraySize = min(maxDictionaryWordLength, inputLength)
        var scores = [SegmentationScore](repeating: SegmentationScore(), count: arraySize)
        var links = [SegmentationLink](repeating: SegmentationLink(), count: inputLength + 1)
        var circularIndex = -1

        // Outer loop (columns): all possible part start positions
        for j in 0 ..< inputLength {
            // Inner loop (rows): all possible part lengths (from start position)

            for i in 1 ... min(inputLength - j, maxDictionaryWordLength) {
                var partSubstring = input[boundaries[j]..<boundaries[j + i]]
                
                var separatorLength = 0
                if partSubstring.first?.isWhitespace == true {
                    // Remove leading space for edit distance calculation
                    partSubstring.removeFirst()
                } else {
                    // Space had to be inserted
                    separatorLength = 1
                }

                let part = hasSpaces ? partSubstring.replacingOccurrences(of: " ", with: "") : String(partSubstring)
                let partLength = part.count
                var partDistance = partSubstring.count - partLength
                let partProbabilityLog: Double
                var correctedPart: String

                if let result = lookup(part.lowercased(), verbosity: .top, maxEditDistance: maxEditDistance).first {
                    correctedPart = result.term
                    if part.first?.isUppercase == true {
                        correctedPart = correctedPart.prefix(1).uppercased() + correctedPart.dropFirst()
                    }
                    partDistance += result.distance
                    partProbabilityLog = totalCorpusWords > 0 ? log10(Double(result.count) / Double(totalCorpusWords)) : -.infinity
                } else {
                    correctedPart = part
                    partDistance += partLength
                    partProbabilityLog = totalCorpusWords > 0 ? log10(10.0 / (Double(totalCorpusWords) * pow(10.0, Double(partLength)))) : -.infinity
                }

                let destinationIndex = (i + circularIndex) % arraySize

                if j == 0 {
                    scores[destinationIndex] = SegmentationScore(distance: partDistance, probabilityLog: partProbabilityLog)
                    links[j + i] = SegmentationLink(previousEnd: j, correctedPart: correctedPart, addsSpace: false)
                    continue
                }

                let previous = scores[circularIndex]
                let distanceWithoutSeparator = previous.distance + partDistance
                let distanceWithSeparator = previous.distance + separatorLength + partDistance
                let probability = previous.probabilityLog + partProbabilityLog
                let currentDistance = scores[destinationIndex].distance
                let sameDistance = distanceWithoutSeparator == currentDistance || distanceWithSeparator == currentDistance
                let moreProbable = scores[destinationIndex].probabilityLog < probability
                let shouldReplace = i == maxDictionaryWordLength ||
                    (sameDistance && moreProbable) || distanceWithSeparator < currentDistance
                guard shouldReplace else { continue }

                let attachesPunctuation = correctedPart.count == 1 && correctedPart.first?.isPunctuation == true
                scores[destinationIndex] = SegmentationScore(
                    distance: attachesPunctuation ? distanceWithoutSeparator : distanceWithSeparator,
                    probabilityLog: probability)
                // Prefix j is final before this iteration, so later replacements of
                // future endpoints cannot change the path referenced by this link.
                links[j + i] = SegmentationLink(previousEnd: j, correctedPart: correctedPart,
                                               addsSpace: !attachesPunctuation)
            }
            circularIndex += 1
            if circularIndex == arraySize { circularIndex = 0 }
        }

        var path = [Int]()
        var end = inputLength
        while end > 0 {
            path.append(end)
            end = links[end].previousEnd
        }

        var segmented = ""
        var corrected = ""
        segmented.reserveCapacity(input.utf8.count)
        corrected.reserveCapacity(input.utf8.count)
        for end in path.reversed() {
            let link = links[end]
            var part = input[boundaries[link.previousEnd]..<boundaries[end]]
            if part.first?.isWhitespace == true { part.removeFirst() }
            if link.addsSpace {
                segmented.append(" ")
                corrected.append(" ")
            }
            segmented.append(contentsOf: hasSpaces ? part.replacingOccurrences(of: " ", with: "") : String(part))
            corrected.append(contentsOf: link.correctedPart)
        }
        let score = scores[circularIndex]
        return Segmentation(segmentedString: segmented, correctedString: corrected,
                            distanceSum: score.distance, probabilityLogSum: score.probabilityLog)
    }
    
    /// Completes a correctly spelled Unicode-scalar prefix to different suggestions.
    /// The completion distance is the difference in grapheme-cluster counts.
    /// Results are ordered by frequency; the order of equally frequent words is unspecified.
    /// - Parameters:
    ///   - input: the prefix needed to be completed
    /// - Returns: Array of `SuggestItem`  representing suggested correct spellings for the input string.
    public func complete(_ input: String) -> [SuggestItem] {
        let length = input.count
        // Exclude the final grapheme: the scalar prefix may end inside a word's grapheme.
        let keyLength = min(prefixLength, length - 1)
        var suggestions: [SuggestItem]
        if input.isEmpty {
            suggestions = words.map { SuggestItem(term: $0.term, distance: $0.length, count: $0.count) }
        } else if keyLength >= prefixLength - maxDictionaryEditDistance {
            suggestions = completions(in: deletes[input.prefix(keyLength).hashValue], for: input, length: length)
        } else {
            suggestions = completions(in: words.indices, for: input, length: length)
        }
        suggestions.sort { $0.count > $1.count }
        return suggestions
    }

    private func completions<IDs: Sequence>(in ids: IDs, for input: String, length: Int) -> [SuggestItem]
        where IDs.Element == WordID {
        let prefix = input.utf8
        var suggestions = [SuggestItem]()
        var previous: WordID?
        for id in ids {
            guard id != previous else { continue }
            previous = id // Posting IDs are grouped in insertion order, including hash collisions.
            let word = words[id]
            if word.term.utf8.starts(with: prefix) {
                suggestions.append(SuggestItem(term: word.term, distance: word.length - length, count: word.count))
            }
        }
        return suggestions
    }

    /// Create/Update an entry in the dictionary. For every word there are deletes with an edit distance of 1..maxEditDistance created and added to the dictionary. Every delete entry has a suggestions list, which points to the original term(s) it was created from. 
    /// The dictionary may be dynamically updated (word frequency and new words) at any time by calling CreateDictionaryEntry
    /// - Parameters:
    ///   - key: The word to add to dictionary.
    ///   - count: The frequency count for word. Negative counts are ignored; accumulated word and corpus counts saturate at Int.max.
    public func createDictionaryEntry(key: String, count: Int) {
        var scratch = DeleteScratch()
        createDictionaryEntry(key: key, count: count, scratch: &scratch)
    }

    private func createDictionaryEntry(key: String, count: Int, scratch: inout DeleteScratch) {
        guard count >= 0 else { return }

        totalCorpusWords = addingCounts(totalCorpusWords, count)

        if let wordID = wordIDs[key] {
            if !words[wordID].term.unicodeScalars.elementsEqual(key.unicodeScalars) {
                words[wordID].term = key
            }
            words[wordID].count = addingCounts(count, words[wordID].count)
            return
        }

        let length = key.count
        let wordID = words.count
        words.append(WordRecord(term: key, count: count, length: length))
        wordIDs[key] = wordID
        maxDictionaryWordLength = max(maxDictionaryWordLength, length)

        let prefix = String(key.prefix(prefixLength))
        if isPrintableASCII(prefix) {
            editsPrefix(prefix, length: length, scratch: &scratch)
            for delete in scratch.seen { deletes.append(wordID, forHash: delete.hashValue) }
        } else {
            indexUnicodePrefix(prefix, wordID: wordID)
        }
    }

    private func normalizedEditDistance(_ distance: Int?) -> Int {
        max(0, min(distance ?? maxDictionaryEditDistance, maxDictionaryEditDistance))
    }

    private func addingCounts(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }

    private func clampedCount(_ estimate: Double) -> Int {
        guard estimate > 0 else { return 0 }
        // Double(Int.max) rounds up on 64-bit platforms and cannot be converted back directly.
        guard estimate < Double(Int.max) else { return Int.max }
        return Int(estimate)
    }

    private func parseWords(_ text: String) -> [String] {
        var words = [String]()
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { substring, _, _, _ in
            if let substring {
                words.append(substring)
            }
        }
        return words
    }

    private func indexUnicodePrefix(_ prefix: String, wordID: WordID) {
        var tokens = Array(prefix)
        var keys = Set<Int>()
        func visit(_ start: Int, depth: Int) {
            let key = String(tokens).hashValue
            if keys.insert(key).inserted { deletes.append(wordID, forHash: key) }
            guard depth < maxDictionaryEditDistance else { return }
            for index in start..<tokens.count {
                if index > start, tokens[index] == tokens[index - 1] { continue }
                let removed = tokens.remove(at: index)
                visit(index, depth: depth + 1)
                tokens.insert(removed, at: index)
            }
        }
        visit(0, depth: 0)
    }

    private func editsPrefix(_ prefix: String, length: Int, scratch: inout DeleteScratch) {
        scratch.seen.removeAll(keepingCapacity: scratch.seen.capacity <= 256)
        scratch.pending.removeAll(keepingCapacity: scratch.pending.capacity <= 256)
        if length <= maxDictionaryEditDistance { scratch.seen.insert("") }
        scratch.seen.insert(prefix)
        guard maxDictionaryEditDistance > 0 else { return }
        scratch.pending.append(prefix)
        var cursor = 0, levelEnd = 1, depth = 0
        while cursor < scratch.pending.count {
            if cursor == levelEnd { depth += 1; levelEnd = scratch.pending.count }
            let word = scratch.pending[cursor]
            cursor += 1
            for index in word.indices {
                var delete = word
                delete.remove(at: index)
                if scratch.seen.insert(delete).inserted, depth + 1 < maxDictionaryEditDistance {
                    scratch.pending.append(delete)
                }
            }
        }
    }

    private func isPrintableASCII<S: StringProtocol>(_ text: S) -> Bool {
        text.utf8.allSatisfy { $0 >= 32 && $0 < 127 }
    }
}
