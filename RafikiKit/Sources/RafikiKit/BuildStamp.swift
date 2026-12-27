import Foundation
import RafikiSDK

/// What this app was built from, for the About screen.
public struct BuildStamp: Sendable, Equatable {
    /// The rafiki release this app is built on, which is its version for Apple.
    public let version: String
    /// The app's own release for that version, such as `0.9.20-2`.
    public let release: String
    public let build: String
    public let appCommit: String
    public let rafikiCommit: String
    public let epoch: Int

    /// Reads the keys the build script writes into Info.plist.
    public init(info: [String: Any]) {
        func value(_ key: String) -> String {
            guard let value = info[key] as? String, !value.isEmpty else { return "unknown" }
            return value
        }
        version = value("CFBundleShortVersionString")
        let named = value("RafikiClientRelease")
        release = named == "unknown" ? version : named
        build = value("CFBundleVersion")
        appCommit = value("RafikiClientCommit")
        rafikiCommit = value("RafikiCommit")
        epoch = RafikiProtocol.epoch
    }
}
