// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FreeShiAMy",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "FreeShiAMyCore", targets: ["FreeShiAMyCore"]),
    ],
    targets: [
        .target(
            name: "CFreeShiAMyCore",
            linkerSettings: [.linkedLibrary("compression")]
        ),
        .target(
            name: "FreeShiAMyCore",
            dependencies: ["CFreeShiAMyCore"]
        ),
        .testTarget(
            name: "FreeShiAMyCoreTests",
            dependencies: ["FreeShiAMyCore"]
        ),
    ]
)
