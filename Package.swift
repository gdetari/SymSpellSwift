// swift-tools-version: 5.10
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "SymSpellSwift",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
    ],
    products: [
        .library(
            name: "SymSpellSwift",
            targets: ["SymSpellSwift"])
    ],
    targets: [
        .target(
            name: "SymSpellSwift"),
        .executableTarget(
            name: "Benchmark",
            dependencies: ["SymSpellSwift"],
            resources: [
                .copy("frequency_dictionary_en_30_000.txt"),
                .copy("frequency_dictionary_en_82_765.txt"),
                .copy("frequency_dictionary_en_500_000.txt"),
                .copy("noisy_query_en_1000.txt")
            ]),
        .testTarget(
            name: "SymSpellSwiftTests",
            dependencies: ["SymSpellSwift"],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "SymSpellSwiftPublicAPITests",
            dependencies: ["SymSpellSwift"]
        )
    ]
)
