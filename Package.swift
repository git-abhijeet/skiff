// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "Skiff", platforms: [.macOS(.v14)], products: [.executable(name: "Skiff", targets: ["Skiff"])], targets: [.executableTarget(name: "Skiff"), .testTarget(name: "SkiffTests", dependencies: ["Skiff"])])
