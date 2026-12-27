// swift-tools-version:6.0
import PackageDescription

/// The SDK of a rafiki release, whose number is also the app's version (scripts/stamp.sh).
/// RAFIKI_SDK_PATH names a rafiki checkout to build against instead, for work on the SDK.
let sdk: Package.Dependency =
    Context.environment["RAFIKI_SDK_PATH"].map { .package(name: "rafiki", path: $0) }
    ?? .package(url: "https://github.com/graveland/rafiki.git", exact: "0.9.20")

let package = Package(
    name: "RafikiKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "RafikiKit", targets: ["RafikiKit"])],
    dependencies: [
        sdk,
        // The SDK's own pins, repeated because this package names their types.
        .package(url: "https://github.com/connectrpc/connect-swift.git", exact: "1.2.3"),
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.44.0"),
    ],
    targets: [
        .target(
            name: "RafikiKit",
            dependencies: [
                .product(name: "RafikiSDK", package: "rafiki"),
                .product(name: "Connect", package: "connect-swift"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ]
        ),
        .testTarget(name: "RafikiKitTests", dependencies: ["RafikiKit"]),
    ]
)
