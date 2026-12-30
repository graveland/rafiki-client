import Foundation
import RafikiSDK

/// Why this app and a server cannot work together, with the wording for the screen that says so
/// and for the add-server check.
public enum VersionMismatch: Equatable, Sendable {
    /// They speak different protocol epochs. `daemon` is nil when the server sent none, which
    /// means it is older.
    case epoch(app: Int, daemon: Int?)
    /// The server's API level is below the oldest this app works with.
    case serverTooOld(level: Int)
    /// The server refused this app's API level.
    case appTooOld

    /// The reason a server gives when it refuses a client's version.
    private static let refusal = "protocol_mismatch"

    /// The mismatch an error reports, or nil when it is about something else.
    public init?(_ error: RafikiError) {
        switch error.kind {
        case .epochMismatch(let daemon):
            self = .epoch(app: RafikiProtocol.epoch, daemon: daemon)
        case .apiLevelTooOld(let daemon):
            self = .serverTooOld(level: daemon)
        case .other where error.reason == Self.refusal:
            self = .appTooOld
        default:
            return nil
        }
    }

    private var isAppOlder: Bool {
        switch self {
        case .epoch(let app, let daemon): daemon.map { $0 > app } ?? false
        case .serverTooOld: false
        case .appTooOld: true
        }
    }

    /// Which side is older, and the rafiki release that fits this app.
    public func summary(
        version: String = BuildStamp(info: Bundle.main.infoDictionary ?? [:]).rafikiRelease
    ) -> String {
        isAppOlder
            ? "This app is older than the server. Update the app, which is built for rafiki \(version)."
            : "The server is older than this app. Update rafiki on the server to \(version)."
    }

    /// The numbers behind the summary.
    public var details: [String] {
        switch self {
        case .epoch(let app, let daemon):
            ["App epoch \(app)", daemon.map { "Server epoch \($0)" } ?? "Server epoch: none"]
        case .serverTooOld(let level):
            ["App needs API level \(RafikiProtocol.minDaemonLevel)", "Server API level \(level)"]
        case .appTooOld:
            ["App API level \(RafikiProtocol.apiLevel)"]
        }
    }

    /// The summary and the numbers in one line.
    public var message: String {
        "\(summary()) \(details.joined(separator: ", "))."
    }
}
