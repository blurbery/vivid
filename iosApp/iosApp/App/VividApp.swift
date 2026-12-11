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
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                // The Duo shows no scroll bars on any page.
                .onDuo { $0.scrollIndicators(.hidden) }
        }
    }
}
