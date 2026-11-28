// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SkiffMobile",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [.library(name: "SkiffMobileCore", targets: ["SkiffMobileCore"])],
    targets: [
        .target(name: "SkiffMobileCore"),
        .testTarget(name: "SkiffMobileCoreTests", dependencies: ["SkiffMobileCore"])
    ]
)
