//
// Created by Gabor Detari gabor@detari.dev
// Copyright 2024 Gabor Detari. All rights reserved.
//

import Foundation
import SymSpellSwift
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private struct DictionaryConfiguration {
    let name: String
    let filename: String
    let expectedWordCount: Int

    static let available = [
        Self(name: "30k", filename: "frequency_dictionary_en_30_000", expectedWordCount: 29_159),
        Self(name: "82k", filename: "frequency_dictionary_en_82_765", expectedWordCount: 82_765),
        Self(name: "500k", filename: "frequency_dictionary_en_500_000", expectedWordCount: 500_000)
    ]
}

private struct Options {
    var dictionary = DictionaryConfiguration.available[1]
    var distance = 2
    var prefix = 7
    var repetitions = 3
    var output: URL?
    var loadOnly = false

    init(arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "--load-only" { loadOnly = true; index += 1; continue }
            guard index + 1 < arguments.count else { throw BenchmarkError("Missing value for \(flag)") }
            let value = arguments[index + 1]
            switch flag {
            case "--dictionary":
                guard let configuration = DictionaryConfiguration.available.first(where: { $0.name == value }) else {
                    throw BenchmarkError("Dictionary must be 30k, 82k, or 500k")
                }
                dictionary = configuration
            case "--distance", "--prefix", "--repetitions":
                guard let number = Int(value) else { throw BenchmarkError("Invalid integer for \(flag): \(value)") }
                switch flag {
                case "--distance": distance = number
                case "--prefix": prefix = number
                default: repetitions = number
                }
            case "--output": output = URL(fileURLWithPath: value)
            default: throw BenchmarkError("Unknown argument: \(flag)")
            }
            index += 2
        }
        guard distance >= 0, prefix > max(1, distance), repetitions > 0 else {
            throw BenchmarkError("Require distance >= 0, prefix > max(1, distance), and repetitions > 0")
        }
    }
}

private struct BenchmarkError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private struct Measurement: Codable {
    let name: String
    let operationsPerRepetition: Int
    let milliseconds: [Double]
    let resultCountPerRepetition: Int

    var medianMilliseconds: Double {
        let sorted = milliseconds.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

private struct Report: Codable {
    let operatingSystem: String
    let architecture: String
    let dictionary: String
    let maxEditDistance: Int
    let prefixLength: Int
    let repetitions: Int
    let queryCount: Int
    let wordCount: Int
    let entryCount: Int
    let loadMilliseconds: Double
    let peakRSSBeforeLoadBytes: Int64?
    let peakRSSAfterLoadBytes: Int64?
    let peakRSSAfterWorkloadsBytes: Int64?
    let measurements: [Measurement]
}

private func elapsedMilliseconds(since start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

// Darwin reports bytes. This is the process high-water mark, not live index allocation.
private func peakResidentBytes() -> Int64? {
    #if canImport(Darwin)
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
    return Int64(usage.ru_maxrss)
    #else
    return nil
    #endif
}

private func measure(name: String, operations: Int, repetitions: Int, body: () -> Int) throws -> Measurement {
    let expectedCount = body()
    var times = [Double]()
    for _ in 0..<repetitions {
        let start = DispatchTime.now().uptimeNanoseconds
        let count = body()
        times.append(elapsedMilliseconds(since: start))
        guard count == expectedCount else { throw BenchmarkError("Unstable result count for \(name)") }
    }
    let result = Measurement(name: name, operationsPerRepetition: operations, milliseconds: times,
                             resultCountPerRepetition: expectedCount)
    print("\(name): \(String(format: "%.3f", result.medianMilliseconds)) ms/batch, " +
          "\(String(format: "%.6f", result.medianMilliseconds / Double(operations))) ms/op, \(expectedCount) results")
    return result
}

@main
private struct Benchmark {
    private static func resource(_ name: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: "txt") else {
            throw BenchmarkError("Missing benchmark resource: \(name).txt")
        }
        return url
    }

    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("Benchmark failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] {
            print("Usage: swift run -c release Benchmark [--dictionary 30k|82k|500k] [--distance 2] [--prefix 7] [--repetitions 3] [--output report.json] [--load-only]")
            return
        }
        let options = try Options(arguments: arguments)
        let lines = try String(contentsOf: resource("noisy_query_en_1000"), encoding: .utf8).split(separator: "\n")
        let queries = try lines.enumerated().map { index, line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let distance = Int(fields[2]), distance >= 0 else {
                throw BenchmarkError("Malformed query at line \(index + 1)")
            }
            return String(fields[0])
        }
        guard queries.count == 1_000 else { throw BenchmarkError("Expected 1,000 queries, found \(queries.count)") }

        let engine = SymSpell(maxDictionaryEditDistance: options.distance, prefixLength: options.prefix)
        let dictionaryURL = try resource(options.dictionary.filename)
        let memoryBefore = peakResidentBytes()
        let start = DispatchTime.now().uptimeNanoseconds
        try await engine.loadDictionary(from: dictionaryURL, termCount: options.dictionary.expectedWordCount)
        let loadTime = elapsedMilliseconds(since: start)
        let memoryLoaded = peakResidentBytes()
        guard engine.wordCount == options.dictionary.expectedWordCount else {
            throw BenchmarkError("Expected \(options.dictionary.expectedWordCount) dictionary words, found \(engine.wordCount)")
        }
        print("Loaded \(engine.wordCount) words, \(engine.entryCount) entries in \(String(format: "%.3f", loadTime)) ms")
        if let memoryLoaded { print("Peak process RSS after load: \(String(format: "%.2f", Double(memoryLoaded) / 1_048_576)) MiB") }

        var measurements = [Measurement]()
        if !options.loadOnly {
            let exactQueries = queries.filter { !engine.lookup($0, verbosity: .top, maxEditDistance: 0).isEmpty }
            guard !exactQueries.isEmpty else { throw BenchmarkError("No exact-match queries found") }
            for (name, inputs) in [("exact", exactQueries), ("mixed", queries)] {
                for verbosity in SymSpell.Verbosity.allCases {
                    measurements.append(try measure(name: "\(name).\(verbosity)", operations: inputs.count,
                                                    repetitions: options.repetitions) {
                        inputs.reduce(0) { $0 + engine.lookup($1, verbosity: verbosity).count }
                    })
                }
            }
            measurements.append(try measure(name: "complete", operations: 100, repetitions: options.repetitions) {
                (0..<100).reduce(0) { sum, _ in sum + engine.complete("inter").count }
            })
            let compoundQueries = ["whereis th elove", "can yu readthis messa ge"]
            measurements.append(try measure(name: "compound.unigramsOnly", operations: compoundQueries.count,
                                            repetitions: options.repetitions) {
                compoundQueries.reduce(0) { $0 + engine.lookupCompound($1).count }
            })
            for length in [256, 1_024] {
                let input = String(String(repeating: "thequickbrownfoxjumpsoverthelazydog", count: length / 33 + 1).prefix(length))
                measurements.append(try measure(name: "segmentation.\(length)", operations: 1, repetitions: options.repetitions) {
                    withExtendedLifetime(engine.wordSegmentation(input)) { 1 }
                })
            }
        }
        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "other"
        #endif
        let report = Report(operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                            architecture: architecture, dictionary: options.dictionary.name,
                            maxEditDistance: options.distance, prefixLength: options.prefix,
                            repetitions: options.repetitions, queryCount: queries.count,
                            wordCount: engine.wordCount, entryCount: engine.entryCount,
                            loadMilliseconds: loadTime, peakRSSBeforeLoadBytes: memoryBefore,
                            peakRSSAfterLoadBytes: memoryLoaded, peakRSSAfterWorkloadsBytes: peakResidentBytes(),
                            measurements: measurements)
        if let output = options.output {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: output, options: .atomic)
            print("Report: \(output.path)")
        }
    }
}
