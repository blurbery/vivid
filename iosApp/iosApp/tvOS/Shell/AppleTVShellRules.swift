import Foundation

// Plain rules the Apple TV shell and its settings apply. They build on every
// platform so the iOS test target can check them.

/// Where focus goes after the Apple TV tab list changes.
enum TVVisibleRootsFocusRearm: Equatable {
    case none
    case topMenu
    case content
}

/// Off the root page nothing moves. On it, a bar that held focus takes it
/// back; otherwise content takes it only when its page was removed.
func tvVisibleRootsFocusRearm(
    menuOwnedFocus: Bool,
    isShowingRoot: Bool,
    selectedRootWasRemoved: Bool
) -> TVVisibleRootsFocusRearm {
    guard isShowingRoot else { return .none }
    if menuOwnedFocus { return .topMenu }
    return selectedRootWasRemoved ? .content : .none
}

/// Whether a Home with nothing to show is settled that way, so the top bar
/// may take focus. Until then rows are still on their way, and a normal
/// launch must land on Home's content.
func tvEmptyHomeIsSettled(hasAnswer: Bool, isLoading: Bool, hasError: Bool, awaitsSavedRows: Bool) -> Bool {
    hasAnswer && !isLoading && !hasError && !awaitsSavedRows
}

/// Whether a failed Home refresh still answers what Home shows: the rows it
/// already has stay. A cancelled one says nothing about the server.
func tvHomeFailureIsAnswer(_ error: Error, keepsRows: Bool, taskIsCancelled: Bool) -> Bool {
    keepsRows && !taskIsCancelled && !(error is CancellationError)
}

/// Whether a shown saved library row still waits for its first results. A row
/// that came back empty, or failed and has a message, isn't waiting.
func tvHomeAwaitsSavedRows(shown: [String], withResults: Set<String>, withMessages: Set<String>) -> Bool {
    shown.contains { !withResults.contains($0) && !withMessages.contains($0) }
}

/// A tab bar edit is allowed when editing is, unless it changes the family
/// menu while this device overrides it.
func tvCustomizationMutationIsEnabled(
    allowsEditing: Bool,
    usesDeviceMenuOverride: Bool,
    changesFamilyMenu: Bool
) -> Bool {
    guard allowsEditing else { return false }
    return !(changesFamilyMenu && usesDeviceMenuOverride)
}

/// The saved tab that places Library in the tab bar: the first of Movies,
/// Series and For You, which Library replaces. The saved menu keeps all
/// three for clients that still show them.
func tvTabBarLibraryAnchor(in items: [PrimaryMenuItem]) -> PrimaryMenuItem? {
    items.first { item in
        if case .builtin(let builtin) = item { return builtin != .home }
        return false
    }
}

/// Whether Library sits before Home in the tab bar.
func tvTabBarLibraryLeadsHome(in items: [PrimaryMenuItem]) -> Bool {
    guard let anchor = tvTabBarLibraryAnchor(in: items),
          let library = items.firstIndex(of: anchor),
          let home = items.firstIndex(where: \.isHome) else { return false }
    return library < home
}

/// The saved menu with Home after or before every other saved tab. Movies,
/// Series and For You, which Library stands for, keep their own order.
func tabBarMenu(_ saved: [PrimaryMenuItem], libraryLeads: Bool) -> [PrimaryMenuItem] {
    let home = saved.filter(\.isHome)
    let others = saved.filter { !$0.isHome }
    return libraryLeads ? others + home : home + others
}

/// Who was in use when holding the avatar opened Who's watching, or is now.
struct TVProfileInUse: Equatable {
    let accountID: String?
    let authority: MainTabLibraryAuthority?
}

/// Whether Back on Who's watching returns to the profile that was in use.
/// Only when it was opened from the avatar, that profile is still the one
/// signed in, and it certainly has no PIN (`isLocked` is nil when Vivid can't
/// tell). Otherwise Back leaves the app, as it does at launch.
func tvWhosWatchingBackReturns(
    openedOver: TVProfileInUse?,
    current: TVProfileInUse,
    isLocked: Bool?,
    sessionIsLive: Bool
) -> Bool {
    guard let openedOver, openedOver.accountID != nil, openedOver.authority != nil else { return false }
    return openedOver == current && isLocked == false && sessionIsLive
}

/// Whether Silo has just said that a viewing profile has no PIN of its own.
/// `profiles` is nil when it couldn't be asked, which counts as locked.
func tvSiloProfileIsUnlocked(_ profileID: String?, in profiles: [UserProfile]?) -> Bool {
    guard let profileID, let profile = profiles?.first(where: { $0.id == profileID }) else { return false }
    return !profile.hasPin
}
