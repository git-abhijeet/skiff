// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PhoneBridgeMobile",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [.library(name: "PhoneBridgeMobileCore", targets: ["PhoneBridgeMobileCore"])],
    targets: [
        .target(name: "PhoneBridgeMobileCore"),
        .testTarget(name: "PhoneBridgeMobileCoreTests", dependencies: ["PhoneBridgeMobileCore"])
    ]
)
