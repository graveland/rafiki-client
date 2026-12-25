// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "RafikiKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "RafikiKit", targets: ["RafikiKit"])],
    dependencies: [
        // The SDK is not at the root of the rafiki repo, and SwiftPM fetches a
        // git dependency only from a root Package.swift, so it is used by path.
        .package(name: "RafikiSDK", path: "../../rafiki/sdk/swift"),
        // The SDK's own pins, repeated because this package names their types.
        .package(url: "https://github.com/connectrpc/connect-swift.git", exact: "1.2.3"),
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.44.0"),
    ],
    targets: [
        .target(
            name: "RafikiKit",
            dependencies: [
                "RafikiSDK",
                .product(name: "Connect", package: "connect-swift"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ]
        ),
        .testTarget(name: "RafikiKitTests", dependencies: ["RafikiKit"]),
    ]
)
