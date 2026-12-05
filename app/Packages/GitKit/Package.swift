// swift-tools-version: 6.0
// Git for the app (the Swift side): a small Swift API over libgit2.
// libgit2.xcframework is built by scripts/build-libgit2.sh (not committed).
import PackageDescription

let package = Package(
    name: "GitKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "GitKit", targets: ["GitKit"]),
    ],
    targets: [
        .binaryTarget(name: "Clibgit2", path: "libgit2.xcframework"),
        .target(
            name: "GitKit",
            dependencies: ["Clibgit2"],
            linkerSettings: [
                .linkedLibrary("iconv"),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .testTarget(name: "GitKitTests", dependencies: ["GitKit"]),
    ]
)
