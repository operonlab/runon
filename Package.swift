// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Runon", platforms: [.macOS("27.0")],
    products: [.library(name: "RunonCore", targets: ["RunonCore"]),
               .executable(name: "Runon", targets: ["Runon"])],
    targets: [.target(name: "RunonCore"),
              .executableTarget(name: "Runon", dependencies: ["RunonCore"]),
              .testTarget(name: "RunonCoreTests", dependencies: ["RunonCore"])]
)
