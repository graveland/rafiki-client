// swift-tools-version:6.0
import PackageDescription

/// The SDK of a rafiki release, whose number is also the app's version (scripts/stamp.sh).
/// RAFIKI_SDK_PATH names a rafiki checkout to build against instead, for work on the SDK.
let sdk: Package.Dependency =
    Context.environment["RAFIKI_SDK_PATH"].map { .package(name: "rafiki", path: $0) }
    ?? .package(url: "https://github.com/graveland/rafiki.git", exact: "0.9.27")

let package = Package(
    name: "RafikiKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "RafikiKit", targets: ["RafikiKit"]),
        .library(name: "RafikiPush", targets: ["RafikiPush"]),
    ],
    dependencies: [
        sdk,
        // The SDK's own pins, repeated because this package names their types.
        .package(url: "https://github.com/connectrpc/connect-swift.git", exact: "1.2.3"),
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.44.0"),
        // The parser of MarkdownUI, at the version the app resolves for it.
        .package(url: "https://github.com/swiftlang/swift-cmark", exact: "0.9.0"),
    ],
    targets: [
        .target(
            name: "RafikiKit",
            dependencies: [
                "RafikiPush",
                .product(name: "RafikiSDK", package: "rafiki"),
                .product(name: "Connect", package: "connect-swift"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
            ]
        ),
        // Apart from RafikiKit, because the notification extension may use little memory.
        .target(name: "RafikiPush"),
        .testTarget(name: "RafikiKitTests", dependencies: ["RafikiKit"]),
        .testTarget(name: "RafikiPushTests", dependencies: ["RafikiPush"]),
    ]
)
