// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "PhoneBridge", platforms: [.macOS(.v14)], products: [.executable(name: "PhoneBridge", targets: ["PhoneBridge"])], targets: [.executableTarget(name: "PhoneBridge"), .testTarget(name: "PhoneBridgeTests", dependencies: ["PhoneBridge"])])
