// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "djmixxer",
    platforms: [.macOS(.v26)],
    targets: [
        // Звуковое ядро: деки, растяжение темпа, EQ, фильтр, эхо, автоматизация перехода.
        .target(
            name: "MixCore",
            cxxSettings: [.unsafeFlags(["-O3", "-ffast-math"])]
        ),
        // Анализ треков, выбор перехода, Яндекс Музыка, тексты.
        .target(
            name: "DJKit",
            dependencies: ["MixCore"],
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals"), .unsafeFlags(["-O"])]
        ),
        .executableTarget(
            name: "djmixxer",
            dependencies: ["DJKit"],
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]
        ),
        .testTarget(
            name: "DJKitTests",
            dependencies: ["DJKit", "MixCore"],
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("BareSlashRegexLiterals")]
        ),
    ],
    cxxLanguageStandard: .cxx20
)
