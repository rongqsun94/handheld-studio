// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HandheldStudio",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "HandheldStudio", targets: ["HandheldStudio"]),
        .executable(name: "HandheldAudit", targets: ["HandheldAudit"]),
        .executable(name: "EdenRoomHost", targets: ["EdenRoomHost"]),
        .library(name: "ROMCatalog", targets: ["ROMCatalog"]),
        .library(name: "RetroBridge", targets: ["RetroBridge"]),
        .library(name: "StudioCoreSupport", targets: ["StudioCoreSupport"]),
        .library(name: "LANTransfer", targets: ["LANTransfer"])
    ],
    targets: [
        .target(name: "RetroBridge",
                cSettings: [.define("HANDHELD_NATIVE_OPENGL", .when(platforms: [.macOS])),
                            .define("HANDHELD_NATIVE_VULKAN", .when(platforms: [.macOS]))],
                linkerSettings: [.linkedFramework("OpenGL", .when(platforms: [.macOS])),
                                 .linkedFramework("IOSurface", .when(platforms: [.macOS])),
                                 .linkedFramework("CoreFoundation", .when(platforms: [.macOS]))]),
        .target(name: "ModernPlatforms", dependencies: ["ROMCatalog"]),
        .target(name: "ROMArchiveBridge",
                linkerSettings: [.linkedLibrary("archive"), .linkedFramework("CoreFoundation")]),
        .target(name: "ZstdDecoder", exclude: ["LICENSE", "README.md"]),
        .target(name: "ROMCatalog", dependencies: ["ZstdDecoder"]),
        .target(name: "StudioCoreSupport", dependencies: ["RetroBridge", "ROMCatalog"],
                resources: [.process("Resources")]),
        .target(name: "LANTransfer"),
        .executableTarget(name: "HandheldStudio", dependencies: ["StudioCoreSupport", "RetroBridge", "ModernPlatforms", "ROMCatalog", "ROMArchiveBridge"]),
        .executableTarget(name: "HandheldAudit", dependencies: ["RetroBridge", "ROMCatalog", "StudioCoreSupport"]),
        .executableTarget(name: "EdenRoomHost"),
        .testTarget(name: "HandheldStudioTests", dependencies: ["HandheldStudio", "StudioCoreSupport"])
    ]
)
