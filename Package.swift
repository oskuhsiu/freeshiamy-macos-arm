// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FreeShiAMy",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "FreeShiAMyIME", targets: ["FreeShiAMyIME"]),
        .executable(name: "FreeShiAMySetup", targets: ["FreeShiAMySetup"]),
    ],
    targets: [
        .target(name: "FreeShiAMyCore"),
        .executableTarget(name: "FreeShiAMyIME", dependencies: ["FreeShiAMyCore"]),
        .executableTarget(name: "FreeShiAMySetup"),
        .testTarget(name: "FreeShiAMyCoreTests", dependencies: ["FreeShiAMyCore"]),
    ]
)
