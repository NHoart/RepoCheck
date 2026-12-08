import Foundation
import UserNotifications

final class NotificationManager {
    static let shared = NotificationManager()

    private init() {}

    @discardableResult
    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    func post(pulls: [PullRequestInfo], readyIDs: Set<Int>) {
        let center = UNUserNotificationCenter.current()
        for pull in pulls.prefix(6) {
            let content = UNMutableNotificationContent()
            content.sound = .default
            content.userInfo = ["url": pull.url.absoluteString]
            content.threadIdentifier = "repocheck.\(pull.repoFullName)"

            if readyIDs.contains(pull.id) {
                content.title = "Bereit zum Mergen"
                content.body = "\(pull.title) · \(pull.author.login) · \(pull.repoFullName)"
            } else {
                content.title = "Neuer Pull Request"
                content.body = "\(pull.title) · \(pull.author.login) · \(pull.repoFullName)"
            }

            let request = UNNotificationRequest(
                identifier: "pr-\(pull.id)-\(Int(Date().timeIntervalSince1970))",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
        }
    }
}
