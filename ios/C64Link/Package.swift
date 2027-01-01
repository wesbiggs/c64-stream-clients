// swift-tools-version:5.9
import PackageDescription

// Everything the app does that isn't drawing: no UIKit, so it also builds and is tested on Linux.
let package = Package(
    name: "C64Link",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "C64Link", targets: ["C64Link"])],
    targets: [
        .target(name: "C64Link"),
        .executableTarget(name: "c64link", dependencies: ["C64Link"], path: "Sources/c64link-tool"),
        .testTarget(name: "C64LinkTests", dependencies: ["C64Link"]),
    ]
)
