import Foundation
import UserNotifications

/// macOS notifications. They need a real app bundle, so they are skipped under `swift run`.
enum Notifier {
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func post(title: String, body: String, pane: UUID) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = ["pane": pane.uuidString]
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
