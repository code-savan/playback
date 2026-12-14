// swift-tools-version:5.10
import PackageDescription

// Dev builds link against Homebrew's mpv and FFmpeg (/opt/homebrew).
// Release builds will bundle universal, macOS 12 builds of these libraries (milestone 9).
let brewInclude = "-I/opt/homebrew/include"
let brewLib = "-L/opt/homebrew/lib"

let package = Package(
    name: "Playback",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "Playback", targets: ["Playback"]),
        .executable(name: "PlaybackQLThumb", targets: ["PlaybackQLThumb"]),
        .executable(name: "PlaybackQLPreview", targets: ["PlaybackQLPreview"]),
    ],
    targets: [
        .systemLibrary(name: "CMPV", path: "Sources/CMPV"),
        .target(
            name: "CThumb",
            path: "Sources/CThumb",
            cSettings: [.unsafeFlags([brewInclude])],
            linkerSettings: [
                .unsafeFlags([brewLib]),
                .linkedLibrary("avformat"), .linkedLibrary("avcodec"),
                .linkedLibrary("swscale"), .linkedLibrary("avutil"), .linkedLibrary("swresample"),
            ]
        ),
        .target(
            name: "PlaybackCore",
            dependencies: ["CThumb"],
            path: "Sources/PlaybackCore"
        ),
        .executableTarget(
            name: "Playback",
            dependencies: ["CMPV", "PlaybackCore"],
            path: "Sources/Playback",
            swiftSettings: [.unsafeFlags([brewInclude])],
            linkerSettings: [
                .unsafeFlags([brewLib, "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib"]),
                .linkedFramework("OpenGL"),
            ]
        ),
        // Quick Look extensions: assembled into .appex bundles by scripts/build-quicklook.sh.
        .executableTarget(
            name: "PlaybackQLThumb",
            dependencies: ["PlaybackCore"],
            path: "Sources/PlaybackQLThumb",
            linkerSettings: [
                .unsafeFlags([brewLib, "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib", "-Xlinker", "-application_extension"]),
                .linkedFramework("QuickLookThumbnailing"),
            ]
        ),
        .executableTarget(
            name: "PlaybackQLPreview",
            dependencies: ["PlaybackCore"],
            path: "Sources/PlaybackQLPreview",
            linkerSettings: [
                .unsafeFlags([brewLib, "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib", "-Xlinker", "-application_extension"]),
                .linkedFramework("Quartz"),
            ]
        ),
    ]
)
