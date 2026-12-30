import SwiftUI

@main
struct VividApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(VividAppDelegate.self) private var appDelegate
    #endif

    init() {
        AppleDeviceIdentity.recordDeviceValues()
        FreshInstallLocalData.prepare()
        #if os(tvOS)
        TVFrameHitchMonitor.installIfRequested()
        #endif
        PosterImageCache.install()
        LaunchTimeline.recordProcessStart()
        AppHealthMonitor.install()
        // From here on a changed choice is dated as it's made, whether or not
        // iCloud is there.
        Task { @MainActor in ChoicesCloudSync.shared.start() }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // The Duo shows no scroll bars on any page.
                .onDuo { $0.scrollIndicators(.hidden) }
        }
    }
}
