#if os(iOS)
@preconcurrency import BackgroundTasks
import Foundation
import UserNotifications

/// Keeps series monitoring and server-prepared downloads moving while Vivid
/// is in the background. Transfers carry on without it.
enum DownloadBackgroundRefresh {
    /// Listed under `BGTaskSchedulerPermittedIdentifiers` in Info.plist.
    private static let identifier = "com.blurbery.vivid.downloads-refresh"

    /// Must run before launch finishes; the system traps otherwise.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refresh)
        }
    }

    /// Asks for a refresh in 4 hours, or 15 minutes when `soon` or when offline
    /// viewing waits to be sent. iOS decides when it runs. Replaces any
    /// earlier request.
    @MainActor static func schedule(soon: Bool) {
        submit(soon: soon || DownloadManager.shared.hasUnsentViewing)
    }

    private static func submit(soon: Bool) {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: soon ? 15 * 60 : 4 * 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The simulator, or Background App Refresh turned off.
            DownloadEngine.log.debug("Couldn't schedule the downloads refresh: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // Scheduled first, so an expiry or crash can't drop the schedule.
        submit(soon: false)
        let work = Task { @MainActor in
            // A cold background launch arrives before startup has retargeted.
            if let serverId = ServerRegistry.shared.activeServerId, !serverId.isEmpty {
                await TokenStore.shared.retargetActiveServer(serverId: serverId)
            }
            let manager = DownloadManager.shared
            await manager.onAppActive()
            let isWaiting = manager.hasServerPreparingDownloads || !manager.waitingDownloads.isEmpty
                || manager.hasUnsentViewing
            if manager.downloadsEnabled, isWaiting { submit(soon: true) }
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}

extension DownloadEngine {
    /// Whether a profile's downloads are kept off the lock screen: it has a
    /// PIN, or whether it has one can't be told.
    @MainActor static func hidesTitles(of owner: DownloadScope?) -> Bool {
        guard let owner else { return true }
        return ProfilePINCheck.current.hasPIN(serverID: owner.serverId, profileID: owner.profileId) != false
    }

    /// Local notices for finished, failed and newly queued downloads. They
    /// open the Downloads tab, and are posted only with permission given.
    /// `owner` is the profile the downloads belong to; one with a PIN gets
    /// notices that name nothing.
    enum Alerts {
        @MainActor static func completed(_ record: DownloadRecord, owner: DownloadScope?) {
            post(id: "download-completed-\(record.id)") {
                completedBody(record, hidesTitles: DownloadEngine.hidesTitles(of: owner))
            }
        }

        @MainActor static func failed(_ record: DownloadRecord, owner: DownloadScope?) {
            post(id: "download-failed-\(record.id)") {
                failedBody(record, hidesTitles: DownloadEngine.hidesTitles(of: owner))
            }
        }

        @MainActor static func newEpisodes(count: Int, seriesTitles: Set<String>, owner: DownloadScope?) {
            guard count > 0 else { return }
            post(id: "downloads-monitoring-\(UUID().uuidString)") {
                newEpisodesBody(count: count, seriesTitles: seriesTitles, hidesTitles: DownloadEngine.hidesTitles(of: owner))
            }
        }

        static func completedBody(_ record: DownloadRecord, hidesTitles: Bool) -> String {
            guard !hidesTitles else {
                return String(localized: "A download is ready to watch offline.",
                              comment: "Notification when a download finishes, for a profile with a PIN, without the title")
            }
            let name = displayName(record)
            return String(localized: "\(name) is ready to watch offline",
                          comment: "Notification when a download finishes. The title, e.g. Exodus (S2E8)")
        }

        static func failedBody(_ record: DownloadRecord, hidesTitles: Bool) -> String {
            guard !hidesTitles else { return String(localized: "Download failed") }
            let name = displayName(record)
            return String(localized: "Download failed: \(name)",
                          comment: "Notification when a download fails. The title, e.g. Exodus (S2E8)")
        }

        static func newEpisodesBody(count: Int, seriesTitles: Set<String>, hidesTitles: Bool) -> String {
            if !hidesTitles, seriesTitles.count == 1, let series = seriesTitles.first {
                return String(localized: "\(count) new episodes of \(series) are downloading",
                              comment: "Notification when monitoring queues new episodes of one series")
            } else {
                return String(localized: "\(count) new episodes are downloading",
                              comment: "Notification when monitoring queues new episodes of several series")
            }
        }

        /// The series title, else the title, else "Download"; with the season
        /// and episode when both are known, as in "Exodus (S2E8)".
        static func displayName(_ record: DownloadRecord) -> String {
            let name = record.seriesTitle ?? record.title ?? String(
                localized: "download.noun", defaultValue: "Download",
                comment: "Noun: one download that has no title. Not the Download button."
            )
            guard let season = record.seasonNumber, let episode = record.episodeNumber else { return name }
            return String(localized: "\(name) (S\(String(season))E\(String(episode)))",
                          comment: "A series title with its season and episode, e.g. Exodus (S2E8)")
        }

        /// `body` is asked for after the permission check, so a PIN set
        /// meanwhile still counts.
        private static func post(id: String, body: @escaping @MainActor @Sendable () -> String) {
            Task {
                let center = UNUserNotificationCenter.current()
                let settings = await center.notificationSettings()
                guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
                let text = await body()
                let content = UNMutableNotificationContent()
                content.body = text
                content.sound = .default
                content.userInfo = [NotificationDeepLinkCoordinator.urlUserInfoKey: "vivid://downloads"]
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            }
        }
    }
}
#endif
