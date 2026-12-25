// swift-tools-version: 6.0
import PackageDescription

// Draws the app icon and the README images. Run it with Scripts/make_brand_assets.sh.
let package = Package(
    name: "BrandAssets",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../Packages/LakeshotKit")],
    targets: [
        .executableTarget(
            name: "BrandAssets",
            dependencies: ["CoreDomain", "LakeshotDesignSystem", "AnnotationCanvas", "MacSystemBridge", "LakeshotUI"]
                .map { .product(name: $0, package: "LakeshotKit") }
        )
    ]
)
