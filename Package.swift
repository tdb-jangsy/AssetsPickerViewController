// swift-tools-version:5.3
import PackageDescription

let package = Package(
    name: "AssetsPickerViewController",
    defaultLocalization: "en",
    platforms: [.iOS(.v14)],
    products: [
        .library(
            name: "AssetsPickerViewController",
            targets: ["AssetsPickerViewController"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/SnapKit/SnapKit", "5.0.1"..<"7.0.0")
    ],
    targets: [
        .target(
            name: "AssetsPickerViewController",
            dependencies: ["SnapKit"],
            path: "AssetsPickerViewController",
            sources: ["Classes"],
            resources: [.process("Assets")]
        )
    ],
    swiftLanguageVersions: [.v4_2, .v5]
)
