import Foundation
import RafikiSDK

/// What this app was built from, for the About screen.
public struct BuildStamp: Sendable, Equatable {
    /// The app's version, which is the first two parts of `rafikiRelease`.
    public let version: String
    /// The number of commits, which tells the builds of one version apart.
    public let build: String
    public let appCommit: String
    /// The rafiki release this app is built on, such as `0.10.0`.
    public let rafikiRelease: String
    public let rafikiCommit: String
    public let epoch: Int

    /// Reads the keys the build script writes into Info.plist.
    public init(info: [String: Any]) {
        func value(_ key: String) -> String {
            guard let value = info[key] as? String, !value.isEmpty else { return "unknown" }
            return value
        }
        version = value("CFBundleShortVersionString")
        build = value("CFBundleVersion")
        appCommit = value("RafikiClientCommit")
        rafikiRelease = value("RafikiRelease")
        rafikiCommit = value("RafikiCommit")
        epoch = RafikiProtocol.epoch
    }
}
