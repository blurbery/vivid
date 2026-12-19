#if os(tvOS) || os(iOS)
import SwiftUI

/// Finds the other viewing profiles on the signed-in Silo login and adds them
/// as saved profiles from a saved profile's settings. Each one added gets its
/// own session through device sign-in, approved by the signed-in session.
@Observable @MainActor
final class SiloHouseholdSearch {
    enum Phase: Equatable { case idle, searching, results, failed }

    private(set) var phase: Phase = .idle
    /// Members found that aren't saved on this device, primary first.
    private(set) var profiles: [UserProfile] = []
    private(set) var addingID: String?
    private(set) var message: String?
    var pinProfile: UserProfile?
    private var profileCount = 0
    /// A session approved for a member whose PIN is still being entered, so a
    /// mistyped PIN doesn't start another sign-in.
    private var approved: (profileID: String, accessToken: String, refreshToken: String)?

    func search(for account: TVSavedAccount) async {
        guard phase != .searching else { return }
        phase = .searching
        message = nil
        // Keep "Searching for accounts" up long enough to read.
        async let minimumDisplay: Void? = try? Task.sleep(for: .milliseconds(900))
        do {
            let all = try await AuthService.shared.getProfiles()
            _ = await minimumDisplay
            let store = TVSavedAccountStore.shared
            profileCount = all.count
            profiles = (all.filter(\.isPrimary) + all.filter { !$0.isPrimary }).filter {
                !store.hasSavedProfile($0, serverID: account.serverID, userID: account.userID, profileCount: all.count)
            }
            if profiles.isEmpty { message = String(localized: "Every profile on this account is already on this device.") }
            phase = .results
        } catch {
            _ = await minimumDisplay
            message = String(localized: "Couldn’t search for accounts. Try again.")
            phase = .failed
        }
    }

    func choose(_ profile: UserProfile, for account: TVSavedAccount) async {
        guard addingID == nil else { return }
        guard TVSavedAccountStore.shared.canAddAccount else {
            message = String(localized: "You can save up to eight profiles. Delete one to add another.")
            return
        }
        if profile.hasPin {
            pinProfile = profile
            return
        }
        await add(profile, pin: nil, for: account)
    }

    /// Adds a member whose PIN was typed on the pad. The pad stays open for
    /// a refused PIN; any other ending closes it and shows on the page.
    func submitPIN(_ pin: String, profile: UserProfile, for account: TVSavedAccount) async -> PINEntryOutcome {
        if let refusal = await add(profile, pin: pin, for: account) { return .rejected(refusal) }
        return pinProfile == nil ? .accepted : .dismissed
    }

    /// Adds a member as a saved profile. Returns why the server refused the
    /// PIN when it did, which leaves the PIN pad open; nil for every other
    /// ending, which closes it.
    @discardableResult
    func add(_ profile: UserProfile, pin: String?, for account: TVSavedAccount) async -> String? {
        // The pad stays up while its PIN is checked.
        if pin == nil { pinProfile = nil }
        addingID = profile.id
        message = nil
        defer { addingID = nil }
        // Only the PIN check's own answer belongs on the pad.
        var checkingPIN = false
        do {
            let session: (accessToken: String, refreshToken: String)
            if let approved, approved.profileID == profile.id {
                session = (approved.accessToken, approved.refreshToken)
            } else {
                discardApproved(account)
                session = try await AuthService.shared.approvedSiloSession()
                approved = (profile.id, session.accessToken, session.refreshToken)
            }
            var profileToken: String?
            if let pin {
                guard let server = ServerRegistry.shared.entry(with: account.serverID) else { throw HTTPError.serverUrlNotConfigured }
                let route = ServerRegistry.shared.route(for: server)
                checkingPIN = true
                do {
                    profileToken = try await HTTPClient.shared.verifyProfilePIN(
                        serverURL: route, accessToken: session.accessToken, profileID: profile.id, pin: pin
                    )
                } catch where LoginPreparationFailure.classify(error, enteredPIN: false) == .unreachable {
                    // This request never reports reachability, so the
                    // address in use is checked here, and the PIN tried once
                    // more where the server answers.
                    guard let moved = await ServerRouteCoordinator.shared.recoverRoute(forServerID: account.serverID),
                          ServerRegistry.comparisonKey(for: moved) != ServerRegistry.comparisonKey(for: route) else { throw error }
                    profileToken = try await HTTPClient.shared.verifyProfilePIN(
                        serverURL: moved, accessToken: session.accessToken, profileID: profile.id, pin: pin
                    )
                }
                guard profileToken != nil else {
                    return String(localized: "That PIN didn’t match. Try again.")
                }
            }
            pinProfile = nil
            let saved = TVSavedAccountSession(accessToken: session.accessToken, refreshToken: session.refreshToken,
                                              profile: profile, profileToken: profileToken)
            guard TVSavedAccountStore.shared.addHouseholdProfile(profile, profileCount: profileCount,
                                                                 session: saved, alongside: account) else {
                message = String(localized: "Couldn’t add \(profile.name). Try again.")
                discardApproved(account)
                return nil
            }
            approved = nil
            // On this device now, so it leaves the list.
            profiles.removeAll { $0.id == profile.id }
            message = profiles.isEmpty ? String(localized: "Every profile on this account is now on this device.") : nil
        } catch {
            discardApproved(account)
            if case HTTPError.http(let status, _) = error, status == 429 {
                let wait = String(localized: "Too many attempts. Wait a minute, then try again.")
                // Said on the pad when the PIN check itself was limited.
                // A limit on the sign-in before it closes the pad.
                if Self.staysOnPINPad(checkingPIN: checkingPIN, padIsShowing: pinProfile != nil) { return wait }
                pinProfile = nil
                message = wait
            } else {
                pinProfile = nil
                message = String(localized: "Couldn’t add \(profile.name). Try again.")
            }
        }
        return nil
    }

    /// A "too many attempts" answer stays on the pad only when it answered
    /// the PIN check and the pad is up.
    nonisolated static func staysOnPINPad(checkingPIN: Bool, padIsShowing: Bool) -> Bool {
        checkingPIN && padIsShowing
    }

    func cancelPIN(for account: TVSavedAccount) {
        pinProfile = nil
        discardApproved(account)
    }

    /// Signs out a session approved for a member that wasn't saved.
    private func discardApproved(_ account: TVSavedAccount) {
        guard let approved else { return }
        self.approved = nil
        guard let server = ServerRegistry.shared.entry(with: account.serverID) else { return }
        let route = ServerRegistry.shared.route(for: server)
        let routeKey = ServerRegistry.comparisonKey(for: route)
        Task {
            guard !(await HTTPClient.shared.logoutSession(serverURL: route, accessToken: approved.accessToken)) else { return }
            // The server wasn't reached there (no reply, or a proxy reporting
            // it down): each other address that answers as this server is
            // tried in turn, even when the one in use still answers checks.
            let latest = ServerRegistry.shared.entry(with: server.id) ?? server
            for address in latest.addresses where ServerRegistry.comparisonKey(for: address) != routeKey {
                guard await ServerRouteCoordinator.shared.answersAsSameServer(address, entry: latest) else { continue }
                if await HTTPClient.shared.logoutSession(serverURL: address, accessToken: approved.accessToken) { return }
            }
        }
    }
}

/// A household member found by Search for Accounts, in the saved-profile
/// circle style.
struct SiloHouseholdTile: View {
    let profile: UserProfile
    let account: TVSavedAccount
    let isAdding: Bool
    var avatarSize: CGFloat = 64

    /// On Apple TV the tile only appears in the account editor, so it
    /// follows the settings scale there.
    private func metric(_ value: CGFloat) -> CGFloat {
        #if os(tvOS)
        TVSettingsLayout.scaled(value)
        #else
        value
        #endif
    }

    var body: some View {
        VStack(spacing: metric(avatarSize > 80 ? 14 : 8)) {
            ProfileAvatarView(avatar: profile.avatarEmoji, imageUrl: profile.avatarImageUrl, name: profile.name,
                              size: avatarSize,
                              cacheScope: VividCacheScope.key(serverID: account.serverID, accountID: account.userID,
                                                              profileID: profile.id))
                .overlay {
                    if isAdding {
                        Circle().fill(.black.opacity(0.45))
                        // Compact so the dots fit inside the avatar on Apple TV too.
                        VividLoadingDots(compact: true)
                    }
                }
            VStack(spacing: metric(3)) {
                HStack(spacing: metric(5)) {
                    Text(profile.name).lineLimit(1)
                    if profile.hasPin {
                        Image(systemName: "lock.fill").font(avatarSize > 80 ? .system(size: metric(15)) : .caption2).opacity(0.7)
                    }
                }
                #if os(tvOS)
                .font(.tvSettings(20, weight: .medium))
                #else
                .font(.subheadline.weight(.medium))
                #endif
                Text("Add")
                    #if os(tvOS)
                    .font(.tvSettings(15))
                    #else
                    .font(.caption)
                    #endif
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: avatarSize + metric(40))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(profile.hasPin ? "Add \(profile.name), PIN required" : "Add \(profile.name)")
    }
}
#endif
