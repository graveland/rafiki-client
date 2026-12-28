import Foundation
import UserNotifications

/// What the app and its extension do with a notification of the relay.
public enum PushNotifications {
    /// The fields of a push next to `aps`.
    private static let permitKey = "permit"
    private static let sealedKey = "sealed"
    private static let codeKey = "code"
    /// What an opened notification carries for the app.
    private static let serverKey = "rafikiServer"
    private static let agentKey = "rafikiAgent"
    private static let kindKey = "rafikiKind"
    /// The records the notification stands for. It goes away when none of them is open.
    private static let recordsKey = "rafikiRecords"

    /// The code with which the relay checks that this phone holds its push token.
    public static func code(in userInfo: [AnyHashable: Any]) -> String? {
        userInfo[codeKey] as? String
    }

    /// What no two pushes have in common, not even two that replace each other on the screen: each is
    /// sealed with a key of its own, and each code is random.
    public static func mark(of userInfo: [AnyHashable: Any]) -> String? {
        code(in: userInfo) ?? userInfo[sealedKey] as? String
    }

    /// Opens the message of a push. Nil when it has none that this phone can read.
    public static func open(
        _ userInfo: [AnyHashable: Any], permits: [PushPermit]
    ) -> (message: PushMessage, permit: PushPermit)? {
        guard let name = userInfo[permitKey] as? String,
            let permit = permits.first(where: { $0.permit == name }),
            let text = userInfo[sealedKey] as? String, let sealed = Data(base64Encoded: text),
            let message = try? PushMessage.open(sealed, for: permit)
        else { return nil }
        return (message, permit)
    }

    /// Writes a message into the notification that iOS is about to show.
    public static func fill(
        _ content: UNMutableNotificationContent, with message: PushMessage, permit: PushPermit,
        namesServer: Bool
    ) {
        let text = PushText(message, server: namesServer ? permit.serverName : nil)
        content.title = text.title
        content.subtitle = text.subtitle
        content.body = text.body
        // Notifications of one agent are one stack.
        content.threadIdentifier = "\(permit.permit)/\(message.agentID)"
        content.userInfo[serverKey] = permit.server.uuidString
        content.userInfo[agentKey] = message.agentID
        content.userInfo[kindKey] = message.kindName
        content.userInfo[recordsKey] = message.id.isEmpty ? [] : [message.id] + message.also
    }

    /// What a tap on a notification opens.
    public struct Target: Equatable, Sendable {
        public enum Place: Equatable, Sendable {
            case question(String)
            case agent(String)
            /// A memory with a proposed change.
            case proposal(String)
        }
        public let server: UUID
        public let place: Place

        public init(server: UUID, place: Place) {
            self.server = server
            self.place = place
        }
    }

    public static func target(_ userInfo: [AnyHashable: Any]) -> Target? {
        guard let server = server(userInfo) else { return nil }
        let record = records(userInfo).first
        switch kind(userInfo) {
        case .question: if let record { return Target(server: server, place: .question(record)) }
        case .memory: if let record { return Target(server: server, place: .proposal(record)) }
        default: break
        }
        guard let agent = userInfo[agentKey] as? String, !agent.isEmpty else { return nil }
        return Target(server: server, place: .agent(agent))
    }

    public static func server(_ userInfo: [AnyHashable: Any]) -> UUID? {
        (userInfo[serverKey] as? String).flatMap(UUID.init(uuidString:))
    }

    /// What a notification with records is about. One that an earlier version of the app wrote does
    /// not say, and is about questions.
    private static func kind(_ userInfo: [AnyHashable: Any]) -> PushMessage.Kind {
        (userInfo[kindKey] as? String).flatMap(PushMessage.Kind.init(rawValue:)) ?? .question
    }

    public static func records(_ userInfo: [AnyHashable: Any]) -> [String] {
        userInfo[recordsKey] as? [String] ?? []
    }

    /// Takes away the notifications of `server` of which no record waits any more. One that stands
    /// for several records stays as long as one of them waits. With `kinds`, only those about them,
    /// and with `before`, only those that arrived earlier.
    public static func remove(
        server: UUID, kinds: Set<PushMessage.Kind>? = nil, before: Date = .distantFuture,
        where isClosed: @escaping @Sendable (String) -> Bool
    ) async {
        let center = UNUserNotificationCenter.current()
        let gone = await center.deliveredNotifications().filter { notification in
            let info = notification.request.content.userInfo
            let records = records(info)
            guard kinds?.contains(kind(info)) != false, notification.date < before else {
                return false
            }
            return self.server(info) == server && !records.isEmpty && records.allSatisfy(isClosed)
        }
        center.removeDeliveredNotifications(withIdentifiers: gone.map(\.request.identifier))
    }
}
