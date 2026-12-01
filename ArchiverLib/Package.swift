// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "ArchiverLib",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "ArchiverLib",
            targets: ["ArchiverDatabase", "ArchiverFeatures", "ArchiverIntents"]),
        .library(
            name: "Shared",
            targets: ["Shared"]),
        .library(
            name: "DocumentProcessingPipeline",
            targets: ["DocumentProcessingPipeline"]),
        .library(
            name: "EvaluationSupport",
            targets: ["ArchiverModels", "ContentExtractorStore", "EvaluationCorpus"])
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture",
                 exact: "1.26.2",
                 traits: [
                    "ComposableArchitecture2Deprecations",
                    "ComposableArchitecture2DeprecationOverloads"
                 ]),
        .package(url: "https://github.com/pointfreeco/swift-dependencies", exact: "1.17.2"),
        .package(url: "https://github.com/pointfreeco/swift-sharing", exact: "2.10.1"),
        .package(url: "https://github.com/pointfreeco/sqlite-data", exact: "1.12.1"),
        // Pinned to the version sqlite-data resolves; `ArchiverDatabase` needs `ValueObservation` directly.
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.0"),
        .package(url: "https://github.com/pointfreeco/swift-structured-queries", exact: "0.39.2"),
        .package(url: "https://github.com/sideeffect-io/AsyncExtensions", exact: "0.5.5"),
        .package(url: "https://github.com/apple/swift-async-algorithms", exact: "1.1.7"),
        .package(url: "https://github.com/AvdLee/Diagnostics", exact: "7.0.3"),
        .package(url: "https://github.com/apple/swift-log", exact: "1.16.2")
    ],
    targets: [
        .target(name: "ArchiverDatabase",
                dependencies: [
                    "ArchiverModels",
                    .product(name: "GRDB", package: "GRDB.swift"),
                    .product(name: "SQLiteData", package: "sqlite-data"),
                    .product(name: "Dependencies", package: "swift-dependencies"),
                    .product(name: "DependenciesMacros", package: "swift-dependencies"),
                    .product(name: "Logging", package: "swift-log"),
                    .product(name: "Sharing", package: "swift-sharing")
                ]),
        .target(name: "ArchiverFeatures",
                dependencies: [
                    "ArchiverDatabase",
                    "ArchiverModels",
                    "ArchiverIntents",
                    "ArchiverStore",
                    "ContentExtractorStore",
                    "DocumentProcessingPipeline",
                    "Shared",
                    .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                    .product(name: "SQLiteData", package: "sqlite-data"),
                    .product(name: "Diagnostics", package: "Diagnostics"),
                    .product(name: "Logging", package: "swift-log")
                ],
                resources: [
                    .process("Localizable.xcstrings")
                ]),
        .target(name: "ArchiverStore",
                dependencies: [
                    "ArchiverDatabase",
                    "ArchiverModels",
                    "Shared",
                    .product(name: "Dependencies", package: "swift-dependencies"),
                    .product(name: "DependenciesMacros", package: "swift-dependencies"),
                    .product(name: "Logging", package: "swift-log"),
                    .product(name: "Sharing", package: "swift-sharing"),
                    "AsyncExtensions",
                    .product(name: "AsyncAlgorithms", package: "swift-async-algorithms")
                ]),
        .target(name: "ArchiverIntents",
                dependencies: [
                    "ArchiverModels",
                    "Shared"
                ],
                resources: [
                    .process("Localizable.xcstrings")
                ]),
        .target(name: "ArchiverModels",
                dependencies: [
                    .product(name: "Logging", package: "swift-log"),
                    .product(name: "StructuredQueries", package: "swift-structured-queries")
                ],
                resources: [
                    .process("Localizable.xcstrings")
                ]),
        .target(name: "ContentExtractorStore",
                dependencies: [
                    "ArchiverModels",
                    .product(name: "Logging", package: "swift-log")
                ]),
        .target(name: "DocumentProcessingPipeline",
                dependencies: [
                    "ArchiverModels",
                    "ContentExtractorStore",
                    .product(name: "Logging", package: "swift-log")
                ]),
        .target(name: "EvaluationCorpus",
                dependencies: [
                    "ArchiverModels",
                    "ContentExtractorStore"
                ]),
        .executableTarget(name: "EvalCorpusBuilder",
                          dependencies: [
                            "EvaluationCorpus"
                          ]),
        .target(name: "Shared",
                dependencies: [
                    "ArchiverModels",
                    .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                    .product(name: "Logging", package: "swift-log")
                ],
                resources: [
                    .process("Resources/Localizable.xcstrings"),
                    .process("Resources/Assets.xcassets")
                ]),
        .testTarget(
            name: "ArchiverDatabaseTests",
            dependencies: [
                "ArchiverDatabase",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies")
            ],
            resources: [
                .process("assets")
            ]
        ),
        .testTarget(
            name: "ArchiverFeaturesTests",
            dependencies: [
                "ArchiverFeatures",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .testTarget(
            name: "ArchiverStoreTests",
            dependencies: [
                "ArchiverStore",
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .testTarget(
            name: "DocumentProcessingPipelineTests",
            dependencies: ["DocumentProcessingPipeline"],
            resources: [
                .process("assets")
            ]
        ),
        .testTarget(
            name: "ContentExtractorStoreTests",
            dependencies: [
                "ContentExtractorStore",
                "ArchiverModels",
                "ArchiverDatabase",
                "EvaluationCorpus",
                .product(name: "DependenciesTestSupport", package: "swift-dependencies")
            ]
        ),
        .testTarget(
            name: "EvaluationCorpusTests",
            dependencies: [
                "ArchiverModels",
                "EvaluationCorpus"
            ]
        )
    ]
)

for target in package.targets {
    var settings = target.swiftSettings ?? []
    settings.append(contentsOf: [
        .swiftLanguageMode(.v6),
        .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
        .enableUpcomingFeature("InferIsolatedConformances")
    ])
    target.swiftSettings = settings
}
