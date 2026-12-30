// swift-tools-version: 5.9
import PackageDescription

// Optional upstream-enabled build, pending dependency resolution and audit of
// the resolved versions. The default scripts/build.sh needs no downloads.
let package = Package(
    name: "Translator",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "Translator", targets: ["Translator"])],
    dependencies: [
        .package(url: "https://github.com/tisfeng/SelectedTextKit.git", revision: "5f9b1a49b7b9aa16a972cfcf5db29117c3a0deb8")
    ],
    targets: [
        .executableTarget(name: "Translator", dependencies: [
            .product(name: "SelectedTextKit", package: "SelectedTextKit")
        ], path: "Sources/Translator")
    ],
    swiftLanguageVersions: [.v5]
)
