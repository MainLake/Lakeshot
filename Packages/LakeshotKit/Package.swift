// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LakeshotKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CoreDomain", targets: ["CoreDomain"]),
        .library(name: "LakeshotDesignSystem", targets: ["LakeshotDesignSystem"]),
        .library(name: "CaptureEngine", targets: ["CaptureEngine"]),
        .library(name: "MediaEncoding", targets: ["MediaEncoding"]),
        .library(name: "AnnotationCanvas", targets: ["AnnotationCanvas"]),
        .library(name: "MacSystemBridge", targets: ["MacSystemBridge"]),
        .library(name: "LakeshotUI", targets: ["LakeshotUI"])
    ],
    targets: [
        .target(
            name: "CoreDomain",
            dependencies: []
        ),
        .target(
            name: "LakeshotDesignSystem",
            dependencies: ["CoreDomain"]
        ),
        .target(
            name: "CaptureEngine",
            dependencies: ["CoreDomain"]
        ),
        .target(
            name: "MediaEncoding",
            dependencies: ["CoreDomain"]
        ),
        .target(
            name: "AnnotationCanvas",
            dependencies: ["CoreDomain", "LakeshotDesignSystem"]
        ),
        .target(
            name: "MacSystemBridge",
            dependencies: ["CoreDomain"]
        ),
        .target(
            name: "LakeshotUI",
            dependencies: [
                "CoreDomain",
                "LakeshotDesignSystem",
                "AnnotationCanvas",
                "MacSystemBridge"
            ]
        ),
        .testTarget(
            name: "CoreDomainTests",
            dependencies: [
                "CoreDomain",
                "CaptureEngine",
                "LakeshotDesignSystem",
                "AnnotationCanvas",
                "MacSystemBridge",
                "MediaEncoding",
                "LakeshotUI"
            ]
        ),
        .testTarget(
            name: "CaptureEngineTests",
            dependencies: ["CaptureEngine"]
        )
    ]
)
