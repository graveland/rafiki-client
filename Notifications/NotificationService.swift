import RafikiPush
import UserNotifications

/// Opens the sealed text of a push before iOS shows it. When it cannot, the notification keeps
/// the text of the relay, which only says that there is something new.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        guard let permits = try? KeychainPushPermits().permits(),
            let (message, permit) = PushNotifications.open(request.content.userInfo, permits: permits),
            let content = request.content.mutableCopy() as? UNMutableNotificationContent
        else {
            contentHandler(request.content)
            return
        }
        PushNotifications.fill(
            content, with: message, permit: permit, namesServer: permits.count > 1)
        contentHandler(content)
    }
}
