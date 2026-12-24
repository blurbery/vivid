#if os(iOS)
import Foundation
import UIKit
import UserNotifications

/// Turns a tapped local notification into a Vivid link. The latest link is
/// also kept, for a cold launch where the root view isn't listening yet.
@MainActor
final class NotificationDeepLinkCoordinator {
    static let shared = NotificationDeepLinkCoordinator()

    /// Delivered and scheduled notifications already carry this key, so it
    /// never changes.
    nonisolated static let urlUserInfoKey = "silo_url"

    private var pendingURL: URL?

    private init() {}

    /// Only `vivid` links are followed.
    nonisolated static func deepLinkURL(from userInfo: [AnyHashable: Any]) -> URL? {
        guard let raw = userInfo[urlUserInfoKey] as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "vivid" else { return nil }
        return url
    }

    func open(userInfo: [AnyHashable: Any], action: String = UNNotificationDefaultActionIdentifier) {
        guard var url = Self.deepLinkURL(from: userInfo) else { return }
        if action == RequestAlert.playAction { url = RequestAlert.playLink(url) }
        pendingURL = url
        NotificationCenter.default.post(name: .vividDeepLink, object: nil, userInfo: ["url": url])
    }

    func takePendingURL() -> URL? {
        defer { pendingURL = nil }
        return pendingURL
    }

    func clearPendingURL(matching url: URL) {
        if pendingURL?.absoluteString == url.absoluteString { pendingURL = nil }
    }
}

/// Asks for notification permission once, the first time Vivid has a
/// download or series to report on.
@MainActor
enum LocalNotificationAuthorization {
    /// The request in progress, which a second caller waits for rather than
    /// reading the answer before the person has given it.
    private static var request: Task<Void, Never>?

    static func requestIfNeeded() async {
        if let request {
            await request.value
            return
        }
        let task = Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        request = task
        await task.value
        request = nil
    }

    /// Asks when nobody has been asked yet, then returns the answer, for a
    /// setting that only works with notifications allowed.
    static func requestStatus() async -> UNAuthorizationStatus {
        await requestIfNeeded()
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Whether notifications Vivid schedules are shown.
    nonisolated static func allowsAlerts(_ status: UNAuthorizationStatus) -> Bool {
        [.authorized, .provisional, .ephemeral].contains(status)
    }
}

extension VividAppDelegate: @preconcurrency UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories(RequestAlert.categories)
        // Every background task identifier has to be registered before launch finishes.
        DownloadBackgroundRefresh.register()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadSessionDelegate.sessionIdentifier else {
            completionHandler()
            return
        }
        Task { @MainActor in
            DownloadManager.shared.setBackgroundCompletionHandler(completionHandler)
            // A background relaunch arrives before the root view's startup has run.
            if let serverId = ServerRegistry.shared.activeServerId, !serverId.isEmpty {
                await TokenStore.shared.retargetActiveServer(serverId: serverId)
            }
            await DownloadManager.shared.activateScopeIfNeeded()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.identifier.hasPrefix(AvailabilityNotifications.prefix),
           TVSavedAccountStore.shared.selectionIsPending || ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() {
            return []
        }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        await MainActor.run {
            NotificationDeepLinkCoordinator.shared.open(userInfo: userInfo, action: action)
        }
    }
}
#endif
