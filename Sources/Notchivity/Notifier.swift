import AppKit
import NotchivityKit
import UserNotifications

extension Notification.Name {
    /// A clicked notification had no link, so the panel opens instead, like its peek.
    static let openNotchPanel = Notification.Name("openNotchPanel")
}

/// Posts events to Notification Center. Only works from inside a .app bundle; the bare
/// SwiftPM binary has no bundle identifier and UNUserNotificationCenter would crash.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// The PR link rides in the notification itself, so a click still opens it after a relaunch.
    private static let urlKey = "url"
    private static let kindKey = "kind"

    /// Opens the setup checklist for a clicked fault notification; set by the model.
    @MainActor var openChecklist: () -> Void = {}

    var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    /// Routes banner clicks here. Done at launch, without asking permission: the setup row asks.
    func start() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ event: Event) {
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = event.headline
        if let detail = event.detail { content.body = detail }
        content.sound = event.tone == .bad ? .default : nil
        content.userInfo[Self.kindKey] = event.kind.rawValue
        if let url = event.url { content.userInfo[Self.urlKey] = url.absoluteString }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: event.id.uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let kind = (info[Self.kindKey] as? String).flatMap(Event.Kind.init(rawValue:))
        if let link = info[Self.urlKey] as? String, let url = URL(string: link) {
            NSWorkspace.shared.open(url)
        } else if kind == .fetchBroken || kind == .usageBroken {
            Task { @MainActor in openChecklist() }
        } else {
            NotificationCenter.default.post(name: .openNotchPanel, object: nil)
        }
        completionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
