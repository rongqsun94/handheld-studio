// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HandheldStudio",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HandheldStudio", targets: ["HandheldStudio"]),
        .executable(name: "HandheldAudit", targets: ["HandheldAudit"]),
        .executable(name: "EdenRoomHost", targets: ["EdenRoomHost"])
    ],
    targets: [
        .target(name: "RetroBridge",
                cSettings: [.define("HANDHELD_NATIVE_OPENGL", .when(platforms: [.macOS])),
                            .define("HANDHELD_NATIVE_VULKAN", .when(platforms: [.macOS]))],
                linkerSettings: [.linkedFramework("OpenGL", .when(platforms: [.macOS]))]),
        .target(name: "ModernPlatforms", dependencies: ["ROMCatalog"]),
        .target(name: "ROMArchiveBridge",
                linkerSettings: [.linkedLibrary("archive"), .linkedFramework("CoreFoundation")]),
        .target(name: "ZstdDecoder", exclude: ["LICENSE", "README.md"]),
        .target(name: "ROMCatalog", dependencies: ["ZstdDecoder"]),
        .executableTarget(name: "HandheldStudio", dependencies: ["RetroBridge", "ModernPlatforms", "ROMCatalog", "ROMArchiveBridge"]),
        .executableTarget(name: "HandheldAudit", dependencies: ["RetroBridge", "ROMCatalog"]),
        .executableTarget(name: "EdenRoomHost"),
        .testTarget(name: "HandheldStudioTests", dependencies: ["HandheldStudio"])
    ]
)
