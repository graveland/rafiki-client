import Foundation
import RafikiSDK

/// What this app was built from, for the About screen.
public struct BuildStamp: Sendable, Equatable {
    public let version: String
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
        build = value("CFBundleVersion")
        appCommit = value("RafikiClientCommit")
        rafikiCommit = value("RafikiCommit")
        epoch = RafikiProtocol.epoch
    }
}
