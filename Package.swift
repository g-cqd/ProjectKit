// swift-tools-version: 6.2
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .strictMemorySafety(),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .treatAllWarnings(as: .error)
]

let package = Package(
    name: "ProjectKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ProjectKit", targets: ["ProjectKit"]),
        .library(name: "ProjectCore", targets: ["ProjectCore"]),
        .library(name: "PackageGraph", targets: ["PackageGraph"]),
        .library(name: "SourceRules", targets: ["SourceRules"]),
        .library(name: "RatchetCore", targets: ["RatchetCore"])
    ],
    targets: [
        .target(name: "ProjectCore", swiftSettings: strictSettings),
        .target(name: "RatchetCore", dependencies: ["ProjectCore"], swiftSettings: strictSettings),
        .target(name: "PackageGraph", dependencies: ["ProjectCore", "RatchetCore"], swiftSettings: strictSettings),
        .target(name: "SourceRules", dependencies: ["ProjectCore", "RatchetCore"], swiftSettings: strictSettings),
        .target(
            name: "ProjectKit",
            dependencies: ["ProjectCore", "PackageGraph", "SourceRules", "RatchetCore"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "ProjectKitTests",
            dependencies: ["ProjectKit"],
            swiftSettings: strictSettings
        )
    ]
)
